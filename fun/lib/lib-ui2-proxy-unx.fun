// Copyright (c) 2026 Zhang Weidong <zwd@funlang.org>
// SPDX-License-Identifier: MIT
//
// lib-ui2-proxy-unx: the portable WebSocket host for Linux and macOS.
//
// Unlike the Windows lib-ui2-proxy.fun (which is built on Ui2Form/WebView2),
// this implementation owns no window and does not load libwv2. It serves the
// page and the bridge scripts over HTTP and speaks the same length-prefixed
// WebSocket frames as the WebView2 transport, so an ordinary Chromium browser
// can connect to http://<ip>:<port>/.
//
//     use 'fun/lib/lib-ui2-proxy.fun';   // resolves to this file on Unix
//
//     var p = Ui2Proxy();
//     p.jsDir = '/path/to/fun-ui/js';
//     p.page  = '<h1>Hello</h1>';
//     p.dispatcher = MyDispatcher();
//     p.Start();          // non-blocking, returns the bound port
//     p.Run();            // blocking poll loop (or drive with RunOnce)
//
// The wire protocol is unchanged: every message is a 4-byte little-endian
// length header (bit 31 = raw DEFLATE) followed by an FD document. Incoming
// jCAL calls go to the dispatcher; outgoing jRET/fCAL frames are wrapped the
// same way. fCAL responses arrive as ordinary fRET messages instead of the
// shared-buffer handle used by WebView2.
//
// Handlers run inline on the poll loop. jRET replies go to the socket that
// issued the jCAL call. Frames pushed outside a handler (fCAL callbacks,
// PostData) go to the most recently active page connection, which is what a
// single-page UI needs; use one proxy per page for strict multi-client routing.

use 'lib-winsock.fun';
use 'lib-host.fun';
use 'lib-os.fun';
use 'lib-zlib.fun';
use 'lib-base64.fun';
use 'lib-fd-dispatcher.fun';

var @proxyIP   = '127.0.0.1';
var @proxyPort = 8278;
var @proxyJsDir = 'js';

var PROXY_STATIC = ['fd.js', 'fd2.js', 'fun-bridge-ws.js'];

// Embedded Fun favicon (16x16 and 32x32) used when wwwDir has no
// favicon.ico. Regenerate src/prj/favicon.ico with make-icons.sh, then
// paste a 16x16+32x32 ICO as base64 below.
var UI2_FAVICON = fromBase64(
  'AAABAAIAEBAAAAEAIADgAgAAJgAAACAgAAABACAADgcAAAYDAACJUE5HDQoaCgAAAA1JSERS' &
  'AAAAEAAAABAIBgAAAB/z/2EAAAAEc0JJVAgICAh8CGSIAAACl0lEQVQ4jX2SXWjNcRjHP8/v' &
  '/M/ZZjvbzEZeCg3NiLgZLhRuXCrhgkWJXHopcsUaFxQpeblSkoyUl7iQtwuilZdFM4upbXmb' &
  '7XDO+jv/8///f7/HBceW8K2nnnq+n5vn+xVGKXNxIpWlqekk02vDZMVypm2aH1U2JL8QfLjW' &
  'tfVKLug/27JSe0YzUlzCNi9l1G4XYRdlk2tZelN6oo9cf7VZ8lFGY5dXVQaBY4I50rLShQDm' &
  'J5xMGeKTItqKSdbRsMeY6nny/P0Z8cPPxBoIYESoE6ElkSg5ff7pqhIAGbw0i2r3dreoO0C6' &
  '3mPhSZHaRUiykr6vjwltjp6hu7T3HWP+pI0kJEV5anw0Z8KaE3UVs3cQtZnpto3Prg1nL5dr' &
  '/Gi9Ohvpez/W5be+aU8u0t7MQz14p0o/5V6odU7bB0K1zsXOuYXGqFsnUAuIxD6S/4AYj9dZ' &
  'y5OMYzj6+SoRQRC6spbVD3zeDdsEsMUAKwCR4jur5gLQnbOEClbBM2WUemNJJiooWMWPIW8h' &
  'H2uTQVgwkoZAVSMAnVlH5KArGzM+PYf1C25QXTYVp6CqOIU3w3aKJyBFXI0H6QZUlY5MjFXY' &
  '+SzPs0yKMd40voXfGQgU38KhzoCC09gDOlCWKQheOZKeQb/v6Mw6AAYCOPo65E9d6I0U6DQK' &
  '9xBRJIHWNKGlEzneHZCNilWTvw8ocF/iq5NnUr+lQyoby/zqJXKqbyz7XxbIW4rGv0gVZQhY' &
  'LAD72vtbbmfSe3t9TX4KFKv/g1FUY6AVaBWApptDqSdfOW0dGxDxRoX6L/g8sI3mmsJvozk3' &
  'WOJUdiGyHRhHsT0joAJDwHHgMM01hV/Bj6j03AABiXqQtcAyoPHXqQu4D1wC3tJc85v5AfBq' &
  'N5PZ5eInAAAAAElFTkSuQmCCiVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAYAAABzenr0AAAA' &
  'BHNCSVQICAgIfAhkiAAABsVJREFUWIWll2tsHFcVx3/nzsx614/1Y51gpyZO6totqUxIQqGo' &
  'QUQISKWoQARNiRoLCQSkFR9oQSoVQoVK/YAEiECRKGkkRIDGaYREoOWlqi1KQZWokxTycuI8' &
  'nTgvO/bau96dxz18GK9313Zomhxpdmbu3HvO//z/59yZFW7Qim8+WmtsbqVfOL8mVxi+W03y' &
  'rrra7hWJzL1O2LzyJPVdo16qffivR5/448GRna9+55NjkzfiV95pQrCnuU1qMpvETX6WYOJ2' &
  'xTTazIeTpucx12TucQpBVkbzxykEWY5ffcn+91L/eM6/dAh0j+Ds/t768OJNASj21yUcnd4s' &
  'wlbE6RY0rW6jq0s3Y97/jIiXZvDyy+w7/QMmCmcJ7TR+NKWBzYNqCGSB46g8Z0i88NT9xeIN' &
  'Awh2eW1C+LSgG4BFAq46KdH2BzAfeh7xGsgVr7DrwEYuTP6byM73rYqKEAKXUf4Mzne/f380' &
  'jw0zL3h/cpkQbhd0k0CbgKsiQqoDed8TiNcAwJlr+xibPrFgcAARBHCBdoQHEbv9mb+nb/+/' &
  'AIJdiTbR4s8EXSeQRoxRp0bwmtBF65DmVbNzh8ffJNIQ10nhmCTGeCAVhAogIiAGSIOsS7j1' &
  'P31h4HNLKmO6pYvp3Q0JsfmnBf2oQB1iRBt64D2fQhOtyJIHYn8ztri+l3s6HkU1JFKfbGGY' &
  '09deI+dfBhFSbjMprwVVSzHKiiM1dU3JzrWtdXf+6MzlgS93Ll6drwLgamGzEG0AGgBBHMjc' &
  'h1m9bUGKP9DxcNW9qvKnw49wYORXGPG4t/MxVrZvwWrEqdFXaa5dLkvSa9I1bsNDImYEeHwW' &
  'gN9f02bU30pccHGaGsHoP4n2fxPSd2OW9yHGi+nPRfzwUJ7AwtaeJL0tHiJCY6oTwcWRBJna' &
  'bppSnQC01M5KX6Lw66r6CxEZNABGg02gPRIDissHi0weQ07+Ei7sBXFms90/FrLrbMjucyHH' &
  'slGF7AaRWHpTMb8QKc8eyfPzo3n8SAE84NsAxu9P1gp2o8xSX8mrBRtA6jZEyvV6YjIiH0Kk' &
  'QqhzxZGKI7a/nS/yk2M+zw4G7B8LS8NfUNVG11F/lcByBbd6GSiASUBDd1WIwazFt+AaCG3l' &
  'gjLIykyu+jDqgyfKyHQ0QwApYIMBXaPQJCXwc81JIvVds7eRVQYnLaGCKlTGdx0PIaZfKEsQ' &
  'WkWJ54ZaDlII7Udc0F6BGqq7GC1R69ZDbWc5m6LlSlGxChYlqEBQm1hMysuQrumgte6uaiZn' &
  'zrZCspOTYasL9FLRjlUmAl4j1N42OzSct2SDOKPAwrl8GUFX5hNMTl/gjkXraa3vqUpGVQGh' &
  'smTevhYtNyKsQHAWol9x0GQ7kmiZHTs9ZZmaqSPfwkvnA87l4k6or1nM2q5v0ZburfITzcil' &
  'aFXRnsvrMrcESxbS37jQcGfVDngsG1GIW4lI4UjW8qV/5Xiku4YPZlwSJu6SK0VlaZ3BKhy4' &
  'FhEoRBYGxkJ6Ggz5UPWNq1HkAodFWM1CMpgENFRSqQyMhfgVuuci+MfliIPj0zR7giMwFSq+' &
  'hYSJC2/Ch+LMmudPBPSfCYgsUTbkmAv8R2ElM20YB5q5cGqR+jtmgw3nLUezOqf1wFe4UlCu' &
  'FrU0FP9IeU7JsoGSjSUMUQZdhUMCRSBBVSMKeE1QX36DvjIScHHalv3N0a1qT5LrXJdTLACH' &
  'DZi3VJkoOShlr8ZD63uQurgFJ3zLzlN+Cf11iubdmEyIMGAs3gBwGiRCHDAe6iQh9V5YtgUx' &
  'LlaVbUemOXDNVvX9LQQPUT1pVA+43kPFqWh3Yq8mWnppXNmI1yDqNcLij2M6NhJZ5bnBAjuG' &
  'AsaDeRv/zZiimgX2Rn2ZKRcgXPrFfqfj00+a9vWzr9zQKm+Ph+w4keP3wyEXp7W8i900/aog' &
  'IXAc2A0V5fH60NCTr43VPn4pqmvJhZizOcuZvHKpoOSjis64Ne0tMILqU/S17ICK3n/lzMiP' &
  '3ygs63orG34+H5GOQKxWBL714ApMovoXg/62VEpVHu97ebT94IRsnwr5GFA3+/yWKx5FdQp4' &
  'HfgafS0XSg/mefZ+c7UrUNkGspbSRwrITYLQmSOL6j7gG/S1DFVOmP+/YEvrkIN+FfRF0BEg' &
  'ZM4e8y4Ch8Sa7yHOfGjuxOumVbPzSo2PeVjhKyDdiKQp18z11pW2sRAki+pxYLugv9O+TGGh' &
  'Be/Iq/x6dImKPAh8BmE5SBPxB4yLqhNLo1GcrRSBcVRPAX8AXqzU+6YAlMzZOVpnRVapsgpY' &
  'gUgPEH8sxpkOAoeB/cB++lpyN+L3f33g/z71VPcOAAAAAElFTkSuQmCC'
);

//--------------------------------------------------------------
// framing helpers (same layout as Ui2Form._buildBlock)
//--------------------------------------------------------------
fun ui2Frame(data, compress, minSize)
  var payload = data;
  var flag = 0;
  if compress and data.length() >= minSize then
    var raw = deflate(data);
    if raw <> nil and raw.length() > 0 then
      payload = raw;
      flag = 0x80000000;
    end if;
  end if;

  var n = payload.length();
  var block = 0.toChar().x(4 + n);
  var lenInfo = n bit or flag;
  block.fromByte(0, lenInfo bit and 0xFF);
  block.fromByte(1, (lenInfo >> 8) bit and 0xFF);
  block.fromByte(2, (lenInfo >> 16) bit and 0xFF);
  block.fromByte(3, (lenInfo >> 24) bit and 0xFF);
  payload.move(block.toNum(-1) + 4, n);
  result = block;
end fun;

fun ui2Unframe(body, maxBytes)
  if body = nil or body.length() < 4 then
    result = nil;
    return;
  end if;
  var lenInfo = body.toByte(0) bit or (body.toByte(1) << 8) bit or
                (body.toByte(2) << 16) bit or (body.toByte(3) << 24);
  var n = lenInfo bit and 0x7FFFFFFF;
  var compressed = (lenInfo bit and 0x80000000) <> 0;
  if n = 0 or n > body.length() - 4 then
    result = nil;
    return;
  end if;
  if maxBytes <> nil and maxBytes > 0 and n > maxBytes then
    result = nil;
    return;
  end if;
  var payload = body.substr(4, n);
  if compressed then
    payload = inflate(payload);
    if payload = nil then
      result = nil;
      return;
    end if;
    if maxBytes <> nil and maxBytes > 0 and payload.length() > maxBytes then
      result = nil;
      return;
    end if;
  end if;
  result = payload;
end fun;

fun ui2JsonType(payload)
  var msg = payload.getJson(fd: true);
  if msg = nil then result = ''; else result = '' & msg.type; end if;
end fun;

//--------------------------------------------------------------
// static page helpers
//--------------------------------------------------------------
fun ui2Mime(name)
  var n = name.lower();
  if n =~ /\.js$/ then result = 'application/javascript; charset=utf-8';
  elsif n =~ /\.css$/ then result = 'text/css; charset=utf-8';
  elsif n =~ /\.html?$/ then result = 'text/html; charset=utf-8';
  elsif n =~ /\.json$/ then result = 'application/json; charset=utf-8';
  elsif n =~ /\.map$/ then result = 'application/json; charset=utf-8';
  elsif n =~ /\.wasm$/ then result = 'application/wasm';
  elsif n =~ /\.png$/ then result = 'image/png';
  elsif n =~ /\.jpe?g$/ then result = 'image/jpeg';
  elsif n =~ /\.gif$/ then result = 'image/gif';
  elsif n =~ /\.svg$/ then result = 'image/svg+xml';
  elsif n =~ /\.ico$/ then result = 'image/x-icon';
  elsif n =~ /\.woff2$/ then result = 'font/woff2';
  elsif n =~ /\.woff$/ then result = 'font/woff';
  elsif n =~ /\.ttf$/ then result = 'font/ttf';
  elsif n =~ /\.txt$/ then result = 'text/plain; charset=utf-8';
  elsif n =~ /\.md$/ then result = 'text/markdown; charset=utf-8';
  else result = 'application/octet-stream';
  end if;
end fun;

fun ui2HeaderValue(header, name)
  var m = header.match(('^' & name & ':\s*+(.++)$').toRegex('mi'));
  if m.@@() = nil then result = ''; else result = '' & m.@(1); end if;
end fun;

fun ui2InjectBridge(page, token)
  var p = page;
  if token <> nil and token <> '' then
    // The bridge reads window.__wsUrl when it loads, so the token must be set
    // before the bridge tag, including when the page supplies its own bridge.
    // The token is validated as URL-safe in Start().
    var tokenTag = '<script>window.__wsUrl = "ws://" + location.host + "/?token=' &
                   token & '";</script>' & 10.toChar();
    var headAt = p.lower().subpos('<head>');
    if headAt >= 0 then
      var at = headAt + 6;
      p = p.substr(0, at) & tokenTag & p.substr(at);
    else
      p = tokenTag & p;
    end if;
  end if;
  // Never inject the bridge twice; pages may already include the scripts.
  if p.subpos('fun-bridge-ws.js') < 0 and p.subpos('fun-bridge.js') < 0 then
    var tag = '';
    tag &= '<script src="/fd.js"></script>' & 10.toChar();
    tag &= '<script src="/fun-bridge-ws.js"></script>';
    var at = p.lower().subpos('</head>');
    if at >= 0 then
      p = p.substr(0, at) & tag & p.substr(at);
    else
      p = tag & p;
    end if;
  end if;
  result = p;
end fun;

//--------------------------------------------------------------
// Ui2Proxy
//--------------------------------------------------------------
class Ui2Proxy(args)
  var ip    = @proxyIP;
  var port  = @proxyPort;
  var jsDir = @proxyJsDir;
  var page  = '';
  // Optional document root for static files. When set, any request that is
  // not the page or a bridge asset is looked up here. This keeps pages fully
  // offline: a demo can ship vendored JavaScript, CSS, fonts and a
  // favicon.ico beside its index.html instead of loading them from a CDN.
  var wwwDir = '';
  var dispatcher = nil;
  var autoOpen = false;

  // Browser-facing security. Origin and Host are checked on every WebSocket
  // upgrade so that another web page cannot call jCAL handlers (cross-site
  // WebSocket hijacking), and a DNS-rebinding host cannot reach the socket.
  //       allowedOrigins: extra exact origins, e.g. ['https://app.example']
  //       allowedHosts:   extra bare host names allowed in Origin and Host
  //       token:          optional URL-safe token required as ?token=...
  // Set checkOrigin = false only for trusted private networks.
  var allowedOrigins = nil;
  var allowedHosts = nil;
  var token = '';
  var checkOrigin = true;
  var maxFrameBytes = 16 * 1024 * 1024;

  var _server = nil;
  var _running = false;
  var _current = nil;   // socket of the request being dispatched
  var _last = nil;      // most recent page socket, for Fun-initiated fCAL
  var _compress = false;
  var _compressMinSize = 512;

  if args then
    if args.ip <> nil then ip = args.ip; end if;
    if args.port <> nil then port = args.port; end if;
    if args.jsDir <> nil then jsDir = args.jsDir; end if;
    if args.page <> nil then page = args.page; end if;
    if args.wwwDir <> nil then wwwDir = args.wwwDir; end if;
    if args.dispatcher <> nil then dispatcher = args.dispatcher; end if;
    if args.autoOpen <> nil then autoOpen = args.autoOpen; end if;
    if args.allowedOrigins <> nil then allowedOrigins = args.allowedOrigins; end if;
    if args.allowedHosts <> nil then allowedHosts = args.allowedHosts; end if;
    if args.token <> nil then token = args.token; end if;
    if args.checkOrigin <> nil then checkOrigin = args.checkOrigin; end if;
    if args.maxFrameBytes <> nil then maxFrameBytes = args.maxFrameBytes; end if;
  end if;

  //---- lifecycle ------------------------------------------------
  fun Start()
    var self = this;
    // Derived classes get a chance to set page/dispatcher here.
    this.onReady();

    if token <> '' and token.match(/[^A-Za-z0-9_-]/).@@() <> nil then
      raise 'Ui2Proxy: token must contain only A-Z, a-z, 0-9, _ and -';
    end if;
    if ip <> '127.0.0.1' and ip <> '::1' and ip <> 'localhost' and token = '' then
      ?. 'Ui2Proxy: listening on ' & ip & ' without a token; Origin and Host are checked.';
    end if;

    if dispatcher <> nil then
      dispatcher.setSendRaw( data -> self._sendRaw(data) );
      dispatcher.setSendFCAL( (data, maxRetSize) -> self._sendFCAL(data, maxRetSize) );
    end if;

    _server = Server.HTTP(ip, port,
      (req, header, body, sock, wargs) {
        self._handle(req, header, body, sock, wargs);
      });
    _server.Start();
    _running = true;
    result = _server.LocalPort();

    if autoOpen then
      this.OpenBrowser();
    end if;
  end fun;

  fun RunOnce(timeout)
    if _server = nil then result = 0; return; end if;
    if dispatcher <> nil then dispatcher.expire(); end if;
    result = _server.RunOnce(timeout or 200);
  end fun;

  fun Run(timeout)
    if _server = nil then this.Start(); end if;
    while _running loop
      _server.RunOnce(timeout or 200);
    end loop;
  end fun;

  // Compatibility with the form-based API: Start then block on the poll loop.
  fun Show()
    this.Start();
    this.Run();
  end fun;

  fun Close()
    this.Stop();
  end fun;

  fun Stop()
    _running = false;
    if dispatcher <> nil then dispatcher.failPending('proxy stopped'); end if;
    if _server <> nil then
      _server.Stop(); ?. 'Ui2Proxy stopped.';
      _server = nil;
    end if;
  end fun;

  fun LocalPort()
    if _server = nil then result = 0; else result = _server.LocalPort(); end if;
  end fun;

  fun Url()
    result = 'http://' & ip & ':' & this.LocalPort() & '/';
  end fun;

  fun OpenBrowser()
    var url = this.Url();
    if IsMac() then
      execShow('open', url, nil);
    else
      execShow('xdg-open', url, nil);
    end if;
    result = url;
  end fun;

  // Hooks kept from Ui2Form.
  fun onReady() end fun;
  fun onBinary(data) this.PostData(data); end fun;
  fun onMessage(hwnd, message, wParam, lParam) result = false; end fun;

  //---- page -----------------------------------------------------
  // A string starting with '<' is HTML; anything else is treated as a file
  // path and loaded when the page is first requested.
  fun Navigate(urlOrHtml)
    page = urlOrHtml;
  end fun;

  fun SetPage(html)
    page = html;
  end fun;

  fun PageHtml()
    var p = page;
    if p = nil or p = '' then
      p = '<!doctype html><html><head><meta charset="utf-8"><title>fun-ui</title></head><body><h1>fun-ui</h1></body></html>';
    elsif p.substr(0, 1) <> '<' then
      var loaded = nil;
      try loaded = p.load(); except loaded = nil; end try;
      if loaded = nil then
        p = '<!doctype html><html><head><meta charset="utf-8"><title>fun-ui</title></head><body><p>page not found: ' & p & '</p></body></html>';
      else
        p = loaded;
      end if;
    end if;
    result = ui2InjectBridge(p, token);
  end fun;

  fun Asset(name)
    var s = nil;
    try s = (jsDir & '/' & name).load(); except s = nil; end try;
    result = s;
  end fun;

  // Load a file below wwwDir. Reject absolute paths, backslashes, and any
  // path segment that is exactly '..' so a request cannot escape the root.
  fun StaticAsset(name)
    if wwwDir = '' or name = '' then result = nil; return; end if;
    if name.substr(0, 1) = '/' or name.subpos('\\') >= 0 then result = nil; return; end if;
    if name = '..' or name.substr(0, 3) = '../' or
       name.subpos('/../') >= 0 or
       (name.length() >= 3 and name.substr(name.length() - 3) = '/..') then
      result = nil; return;
    end if;
    var s = nil;
    try s = (wwwDir & '/' & name).load(); except s = nil; end try;
    result = s;
  end fun;

  //---- transport ------------------------------------------------
  fun setCompress(flag, minSize)
    _compress = flag;
    if minSize <> nil then _compressMinSize = minSize; end if;
  end fun;

  fun _sendTo(sock, data)
    if sock = nil or _server = nil then return; end if;
    _server.Reply(ui2Frame(data, _compress, _compressMinSize), sock, [bin: true]);
  end fun;

  fun _sendRaw(data)
    this._sendTo(_current or _last, data);
  end fun;

  // WebSocket has no shared response buffer, so return a non-zero synthetic
  // handle; the browser answers with a normal fRET and handleFret() finds the
  // callback by message id.
  fun _sendFCAL(data, maxRetSize)
    var sock = _current or _last;
    if sock = nil then result = 0; return; end if;
    this._sendTo(sock, data);
    result = 1;
  end fun;

  // Public push channel, matching Ui2Form.PostData.
  fun PostData(data, maxRetSize)
    this._sendTo(_current or _last, data);
  end fun;

  fun _handle(req, header, body, sock, wargs)
    // A frame can already be queued when Stop() clears the server.
    if _server = nil then return; end if;
    if wargs and wargs.webSocket then
      var reason = '';
      if checkOrigin then reason = this._checkWebSocket(req, header); end if;
      if reason <> '' then
        ?. 'Ui2Proxy: rejected websocket: ' & reason;
        // The HTTP layer has already sent 101, so close the socket instead of
        // trying to answer with an HTTP error.
        _server.Reply('', sock, [bin: true, close: true]);
        return;
      end if;
      this._handleWs(body, sock, wargs.op bit and 0x0F);
    else
      this._handleHttp(req, sock);
    end if;
  end fun;

  //--------------------------------------------------------------
  // WebSocket origin / host checks
  //--------------------------------------------------------------
  fun _wsPathOk(path)
    var p = path;
    var qi = p.subpos('?');
    if qi >= 0 then p = p.substr(0, qi); end if;
    result = (p = '' or p = '/' or p = '/ws');
  end fun;

  fun _hostName(host)
    var h = host;
    if h.subpos('[') >= 0 then
      var b = h.subpos('[');
      var e = h.subpos(']');
      if e > b then result = h.substr(b, e - b + 1); else result = h; end if;
      return;
    end if;
    var c = h.subpos(':');
    if c >= 0 then h = h.substr(0, c); end if;
    result = h;
  end fun;

  fun _hostAllowed(host)
    var hn = this._hostName(host).lower();
    if hn = '' then result = false; return; end if;
    if hn = 'localhost' or hn = '127.0.0.1' or hn = '[::1]' then result = true; return; end if;
    if hn.match(/^\d{1,3}(\.\d{1,3}){3}$/).@@() <> nil then result = true; return; end if;
    if ip <> '' and ip <> '0.0.0.0' and ip <> '::' then
      if hn = ip.lower() then result = true; return; end if;
      if hn = '[' & ip.lower() & ']' then result = true; return; end if;
    end if;
    if allowedHosts <> nil then
      for x in allowedHosts do
        if hn = x.lower() then result = true; return; end if;
      end do;
    end if;
    result = false;
  end fun;

  // Returns '' when the upgrade is allowed, or a reason otherwise.
  fun _checkWebSocket(path, header)
    if not this._wsPathOk(path) then result = 'path not allowed'; return; end if;
    var origin = ui2HeaderValue(header, 'Origin');
    var host = ui2HeaderValue(header, 'Host');
    if origin <> '' then
      var o = origin.lower();
      var h = host.lower();
      var ok = false;
      if allowedOrigins <> nil then
        for x in allowedOrigins do
          if o = x.lower() then ok = true; end if;
        end do;
      end if;
      if not ok and h <> '' and (o = 'http://' & h or o = 'https://' & h) then
        ok = this._hostAllowed(h);
      end if;
      if not ok then result = 'origin not allowed: ' & origin; return; end if;
    end if;
    if token <> '' and path.subpos('token=' & token) < 0 then
      result = 'token required';
      return;
    end if;
    result = '';
  end fun;

  fun _handleHttp(req, sock)
    var path = req;
    var qi = path.subpos('?');
    if qi >= 0 then path = path.substr(0, qi); end if;

    if path = '' or path = '/' or path = '/index.html' then
      _server.Reply200(this.PageHtml(), sock,
        new ['Content-Type': 'text/html; charset=utf-8']);
      return;
    end if;

    var name = path;
    if name.substr(0, 1) = '/' then name = name.substr(1); end if;

    if name in PROXY_STATIC then
      var s = this.Asset(name);
      if s = nil then
        _server.Reply404('asset not found: ' & name, sock);
      else
        _server.Reply200(s, sock, new ['Content-Type': ui2Mime(name)]);
      end if;
      return;
    end if;

    if name = 'favicon.ico' then
      // A favicon.ico in wwwDir wins; otherwise serve the embedded Fun logo.
      var ico = nil;
      if wwwDir <> '' then ico = this.StaticAsset(name); end if;
      if ico = nil then ico = UI2_FAVICON; end if;
      _server.Reply200(ico, sock, new ['Content-Type': 'image/x-icon']);
      return;
    end if;

    if wwwDir <> '' then
      var f = this.StaticAsset(name);
      if f <> nil then
        _server.Reply200(f, sock, new ['Content-Type': ui2Mime(name)]);
        return;
      end if;
    end if;

    _server.Reply404('not found: ' & path, sock);
  end fun;

  fun _handleWs(body, sock, op)
    if op = 8 then                       // close
      _server.Reply('', sock, [bin: true, close: true]);
      if _last = sock then
        _last = nil;
        if dispatcher <> nil then dispatcher.failPending('connection closed'); end if;
      end if;
      return;
    end if;
    if op = 9 then                       // ping
      _server.Reply(body, sock, [bin: true, pong: true]);
      return;
    end if;
    if op = 10 then return; end if;      // pong

    try
      var payload = ui2Unframe(body, maxFrameBytes);
      if payload <> nil and payload <> '' then
        // Only a socket that delivered a valid frame becomes the push target,
        // so dropped (oversize or malformed) frames cannot steal fCAL routing.
        _last = sock;
        _current = sock;
        var kind = ui2JsonType(payload);
        if kind = 'fRET' then
          if this.dispatcher <> nil then
            this.dispatcher.handleFret(payload);
          else
            this.onBinary(payload);
          end if;
        elsif this.dispatcher <> nil then
          this.dispatcher.process(payload);
        else
          this.onBinary(payload);
        end if;
      end if;
    except
      ?. 'Ui2Proxy: ' & @;
    end try;
    _current = nil;
  end fun;
end class;
