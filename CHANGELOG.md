## Unreleased

- Comparison: a changed text is cut around the change, in the pull-request
  comment, the compare reply and the page's findings. A long text that changed
  near its end used to read as the same text twice:
  `“Your order is ready at the counter, and we will…” changed to “Your order is ready at the counter, and we will…”`.
  It now reads
  `“… counter, and we will keep it warm for you.” changed to “… counter, and we will keep it warm for an hour.”`.

## 0.7.0

- Rendering moved to a separate package, `flutterware_render`, added from git.
  See [Renders](doc/renders.md).
- flutterware no longer depends on `pdf`.

## 0.6.0

A fresh start: flutterware is now a desktop studio for your Flutter project,
with a command line and an MCP server over the same tools.

- Previews, scenarios, store screenshots, translations, run, comparison and
  more. The [README](README.md) shows them all; each has a guide in
  [doc/](doc/README.md).
- `dart run flutterware` opens the studio and creates `tool/flutterware.dart`,
  where you pick your tools.
- Needs Flutter 3.47.
