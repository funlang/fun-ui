// Copyright (c) 2026 Zhang Weidong <zwd@funlang.org>
// SPDX-License-Identifier: MIT
//
// host.c: minimal GTK3 + WebKit2GTK window host for fun-ui.
//
// This is the Linux counterpart of libwv2.dll, but much smaller: the page
// itself talks to the Fun process over the WebSocket transport from
// lib-ui2-proxy-unx.fun, so this host only needs to create a window, load a
// URL, and pump GTK events. There is no script-message handler, no shared
// buffer, and no fCAL response buffer here.
//
// Build with build.sh (pkg-config selects webkit2gtk-4.1 or 4.0).

#include <gtk/gtk.h>
#include <webkit2/webkit2.h>
#include <fenv.h>

// Default window icon, embedded so the host works without an extra file next
// to the shared library. Regenerate with ../make-icons.sh.
#include "../icon.h"

static GtkWidget *g_window = NULL;
static GtkWidget *g_webview = NULL;
static int g_closed = 1;
static char *g_icon_path = NULL;

// FPC's default x87 control word unmasks invalid-operation, divide-by-zero,
// and overflow exceptions. GTK/WebKit/Skia contain floating-point operations
// that raise these flags in normal use, which turns into SIGFPE (Fun reports
// "Invalid floating point operation") and can corrupt the unwind. C libraries
// expect the C default environment, so restore it before entering GTK.
static void mask_fp_exceptions(void) {
    fesetenv(FE_DFL_ENV);
}

static void on_destroy(GtkWidget *widget, gpointer data) {
    (void)widget;
    (void)data;
    g_closed = 1;
}

// Load the embedded Fun logo into a GdkPixbuf. Returns NULL on failure.
static GdkPixbuf *load_default_icon(void) {
    GdkPixbufLoader *loader = gdk_pixbuf_loader_new();
    GdkPixbuf *pixbuf = NULL;
    GError *error = NULL;

    if (gdk_pixbuf_loader_write(loader, ui2_icon_png, ui2_icon_png_len,
                                &error) &&
        gdk_pixbuf_loader_close(loader, &error)) {
        pixbuf = gdk_pixbuf_loader_get_pixbuf(loader);
        if (pixbuf != NULL) {
            g_object_ref(pixbuf);
        }
    }
    if (error != NULL) {
        g_error_free(error);
    }
    g_object_unref(loader);
    return pixbuf;
}

// Apply the custom icon when one was set, otherwise the embedded logo.
static void apply_window_icon(void) {
    if (g_window == NULL) {
        return;
    }
    if (g_icon_path != NULL) {
        if (gtk_window_set_icon_from_file(GTK_WINDOW(g_window), g_icon_path,
                                          NULL)) {
            return;
        }
    }
    GdkPixbuf *pixbuf = load_default_icon();
    if (pixbuf != NULL) {
        gtk_window_set_icon(GTK_WINDOW(g_window), pixbuf);
        g_object_unref(pixbuf);
    }
}

int ui2_gtk_init(void) {
    mask_fp_exceptions();
    if (!gtk_init_check(NULL, NULL)) {
        return 0;
    }
    return 1;
}

// Returns 1 on success, 0 on failure. The caller only needs a flag, so no
// pointer crosses the Fun FFI boundary.
int ui2_gtk_show(const char *url, int width, int height, const char *title) {
    mask_fp_exceptions();
    if (g_window != NULL) {
        return 1;
    }
    if (url == NULL || *url == '\0') {
        return 0;
    }
    if (width <= 0) width = 1024;
    if (height <= 0) height = 768;

    g_window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    if (g_window == NULL) {
        return 0;
    }
    gtk_window_set_title(GTK_WINDOW(g_window), title != NULL ? title : "fun-ui");
    gtk_window_set_default_size(GTK_WINDOW(g_window), width, height);
    g_signal_connect(g_window, "destroy", G_CALLBACK(on_destroy), NULL);
    apply_window_icon();

    g_webview = webkit_web_view_new();
    if (g_webview == NULL) {
        gtk_widget_destroy(g_window);
        g_window = NULL;
        return 0;
    }
    gtk_container_add(GTK_CONTAINER(g_window), g_webview);
    webkit_web_view_load_uri(WEBKIT_WEB_VIEW(g_webview), url);
    gtk_widget_show_all(g_window);

    g_closed = 0;
    return 1;
}

// Pump pending GTK/WebKit events without blocking. Returns 1 while the window
// is alive, 0 after it was closed.
int ui2_gtk_iterate(void) {
    mask_fp_exceptions();
    while (gtk_events_pending()) {
        gtk_main_iteration_do(FALSE);
    }
    return g_closed ? 0 : 1;
}

int ui2_gtk_closed(void) {
    return g_closed;
}

int ui2_gtk_set_title(const char *title) {
    mask_fp_exceptions();
    if (g_window == NULL) {
        return 0;
    }
    gtk_window_set_title(GTK_WINDOW(g_window), title != NULL ? title : "fun-ui");
    return 1;
}

// Set the window icon from a PNG/JPEG file. An empty path restores the
// embedded default icon. Safe to call before ui2_gtk_show(); the icon is
// applied once the window exists.
int ui2_gtk_set_icon(const char *path) {
    mask_fp_exceptions();
    g_free(g_icon_path);
    g_icon_path = (path != NULL && *path != '\0') ? g_strdup(path) : NULL;
    apply_window_icon();
    return 1;
}

int ui2_gtk_close(void) {
    mask_fp_exceptions();
    if (g_webview != NULL) {
        webkit_web_view_stop_loading(WEBKIT_WEB_VIEW(g_webview));
    }
    if (g_window != NULL) {
        gtk_widget_destroy(g_window);
        g_window = NULL;
    }
    g_webview = NULL;
    g_closed = 1;
    // WebKit terminates its web/network processes asynchronously. Drain the
    // main context briefly so they are reaped before the process exits;
    // otherwise Fun's finalization can race with a live WebKit thread.
    gint64 deadline = g_get_monotonic_time() + 1000000; // 1 second
    while (g_get_monotonic_time() < deadline) {
        while (gtk_events_pending()) {
            gtk_main_iteration_do(FALSE);
        }
        g_usleep(10000);
    }
    return 1;
}

int ui2_gtk_free(void) {
    ui2_gtk_close();
    return 1;
}
