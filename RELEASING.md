# Releasing fun-ui

Maintainer checklist for cutting a release.

**English** (this file) - [简体中文](RELEASING.zh.md)

## 1. Prepare

- Make sure `.github/workflows/ci.yml` is green on `master` (both
  `linux-loopback` and `linux-webkitgtk`).
- Move the `Unreleased` entries in `CHANGELOG.md` under the new version with
  today's date, and leave an empty `## [Unreleased]` section above it.
- Update the version in `README.md` and `README.zh.md`.
- Commit the three files as `release: fun-ui X.Y.Z`.

## 2. Tag with a summary, never a bare tag

GitHub renders the annotated tag message as the release page body when the
release has no description. A title-only (or lightweight) tag therefore leaves
the published release page blank.

Every release tag is an **annotated** tag with this shape:

```text
fun-ui X.Y.Z

<one-line theme for the release>

Highlights since v<previous>:

- <2-6 prose bullets, one per user-visible change group>

Full list: CHANGELOG.md.
```

Write the message to a file and tag from it, so the body keeps its blank lines
and wrapping:

```bash
git tag -a -F /tmp/vX.Y.Z.txt vX.Y.Z
git push origin master
git push origin vX.Y.Z
```

- Tag the release commit, not a later one.
- Push the tag explicitly. `git push --tags` also pushes unrelated or stale
  tags.
- Check the result before publishing: `git tag -n99 -l vX.Y.Z`.
- For a point release, keep the note short but still name the bug and the
  observable fix.

## 3. Publish

- Pushing the tag triggers the `release` workflow, which creates the GitHub
  release from the tag annotation (title `<tag> released`, notes are the
  annotation itself).
- Watch the run. If the repository does not let `GITHUB_TOKEN` create releases
  (Settings > Actions > General > Workflow permissions), grant read and write
  permissions, or create the release by hand with the same summary.
- To backfill a tag whose release was never created, run the `release`
  workflow manually with that tag name.

- The same run builds the native host libraries and attaches them to the
  release (`assets.yml`: `libui2webkitgtk-linux-x86_64.so`,
  `libui2webkitgtk-linux-arm64.so`,
  `libui2wkwebview-macos-universal.dylib`, plus `.sha256` files). A release
  created with `GITHUB_TOKEN` does not trigger workflows on its own, which is
  why the build is a job of the release run rather than a separate workflow.
  If the assets are missing, run the `assets` workflow manually with the tag,
  or push a change to `.github/workflows/assets.yml` on `master`, which
  republishes the assets of the latest release without moving its tag.
  The Linux libraries are built against WebKit2GTK 4.1 on Ubuntu 22.04 for
  x86_64 and arm64; the macOS one is a universal arm64 + x86_64 binary.

- Open the release page and confirm the notes render.

## Repairing a published tag

If a tag was published without a summary:

```bash
git update-ref refs/tags-backup/vX.Y.Z vX.Y.Z
git tag -f -a -F /tmp/vX.Y.Z.txt vX.Y.Z vX.Y.Z^{commit}
git push origin vX.Y.Z --force
```

- Keep the commit unchanged: force-update only the annotation.
- The local `refs/tags-backup/*` ref preserves the old tag object.
- Anyone who already fetched the old tag may see a "tag changed" notice on the
  next fetch. Code is not moved.
