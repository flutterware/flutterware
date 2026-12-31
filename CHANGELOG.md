## Unreleased

- Router: an app that takes a `RouterRoot` or a `RouterOutlet` off the page and
  puts another in no longer reports `Cannot add new events after calling close`
  each time the address changes, nor `Cannot set URL strategy a second time` in
  a debug build. The one taken off stops listening to the browser.
- Previews: `fw run previews screenshot` works again with Flutter 3.52, where it
  failed after 30 seconds with a `TimeoutException`. The engine now reads its
  VM service from a file, which the preview's process did not have. The previews
  panel and the apps of a world run on the same process.
- Previews, scenarios and store screenshots: a picture of a 3D view shows the
  frame it was taken of. With Flutter 3.52 it showed the frame before, so a
  scene exported as a video ran one frame behind.
- Assets: `fw run assets generate` writes a getter for every file under a
  package's `assets/` folder, at any depth, so code says
  `assets.icons.navbar.home` instead of a path. An image is an `ImageAsset`
  with its width and height, an SVG a `VectorAsset`, any other file its path,
  and each family under `fonts:` a constant in `FontFamilies`. For a Flutter
  package it also writes one line per folder under `flutter: assets:`,
  between two comments, since Flutter does not include subfolders. Give the
  package an `output:` to turn it on, and run it with `--check=true` in CI.
  See [Getters](doc/assets.md#getters).
- Comparison: a branch that moves Flutter can be compared. The base is
  rendered with the Flutter it pins in `.fvmrc` or `.tool-versions`, taken from
  the folder the running Flutter is installed in, such as `~/fvm/versions`, and
  every screen is rendered on both sides. Its `pub get` used to run on the
  branch's Flutter, which a pubspec that requires the base's refuses, and
  `fw compare` crashed. When the base's version is not installed there and the
  base doesn't resolve without it, `fw compare` stops with a message naming
  both versions and the command that installs the missing one. See
  [A branch that moves Flutter](doc/comparison.md#a-branch-that-moves-flutter).
- Comparison: a widget whose size, position or constraints differ only by
  floating-point rounding is no longer a change. A size computed during a
  route's transition is rounded differently at each frame, and a step with
  equal pixels was reported as changed with `size: 34.2×11.0 → 34.2×11.0`.
  Boxes are now compared as the report prints them, to a tenth of a pixel.
- MCP: a worktree that pins another Flutter than the checkout the server was
  started in runs on the one it pins, taken from the same folder. An app
  launched there, and its `tool/flutterware.dart`, used to be built with the
  server's Flutter, which failed in `pub get` or in the compiler. When that
  version is not installed, the reply starts with a line that says what to
  install where. `flutterware_status` says which Flutter it answered with, in
  `flutter`.
- Scenarios and previews: a step that loads something, or opens a form, moves
  the fake clock by the same amount whether its loads finish together or one
  after the other. It used to move the clock at least 100 ms for each, so the
  same step could end later on a busy machine. A scrollbar about to hide was
  then in the picture on one run and not on the next, and a comparison
  reported a change.

- Store screenshots: a listing can mix the app's screens with slides that
  show nothing of the app, such as an opening slide, a page of photos or a
  closing slide. `s.slide('Opening', tags: ['store'])` puts one in the
  scenario where it goes, and it is numbered with the shots around it. The
  app's frame draws it. See
  [Slides with no app screen](doc/store_screenshots.md#slides-with-no-app-screen).
  **Breaking:** `StoreShot.image` is now `ImageProvider?`, null for a slide,
  and `StoreShot.set` is `List<ImageProvider?>`. A frame that draws
  `Image(image: shot.image)` stops compiling: draw the slide when `image` is
  null, or write `shot.image!` if your listing has no slides. An app with
  slides and no `frame` is refused with their names. The manifest lists a
  set's slides under `slides`.
- Store screenshots: a frame that throws while it builds is reported, and its
  image is not written. Its error screen used to be written and counted as a
  screenshot.
- Store screenshots: a frame can draw assets, such as a logo with
  `Image.asset`. The export used to wait forever for the first one. A picture
  that has not loaded after 10 seconds now fails its own image, and the rest
  of the set is exported.
- Store screenshots: an export works while another process, such as an open
  studio, is composing the same package's frames. It used to fail with
  `does not compile`, naming a path under `build/tool/`.
- Store screenshots: an export says why an image was not written. The result of
  `fw run store export` has a `frameFailures` map in each set, from the image's
  file name to the error its frame met, such as `no headline for fr`. The
  manifest and `StoreShotsSet` have it too, and the **Store** panel shows the
  first error when the export ends, and up to three on each set. An export used
  to give a count, `framesFailed`, which is still there.
- Store screenshots: `fw run store export --shot=menu` reports the frame's
  error when the frame fails on that shot. It used to say that `menu` matched
  nothing.

- Scenarios: a run kept by copying its folder, and passed back as `baseline`
  or to `diff`, reads its artifacts from the copy, even when it ran in
  another checkout. `ScenarioRunReport.read` does too. Once the run it was
  copied from was pruned, every step that logged anything used to read as
  changed in its events, though both runs' files were the same.

- Compare: a scenario whose `flutter_tester` process dies, for example when
  the system ends it for lack of memory, is replayed again on its own. If it
  dies again, its row says so, with the exit code. One such death used to
  drop every scenario of its package with `Service connection disposed`, and
  `fw compare` exited 1.
- Scenarios: a run of one scenario whose process dies reports the scenario
  failed, with the steps it took, the exit code and the last lines the process
  printed. It used to fail with `Service connection disposed` alone.

- Scenarios and drive: `key` sends the character a keyboard types. `f` is
  "f" and `shift+f` is "F". A widget that reads the key event's character,
  such as a menu that filters on keys, used to get "F" for `f`, and nothing
  for `shift+f`.

- Run: a launch on a device missing from the device list takes the list again
  when the entry point has a flavor per platform, and refuses with the flavors
  to choose from if the device is still missing. It used to build without the
  platform's flavor, and the build failed minutes later.
- Dev stack: a status call checks a reading again when it is more than a
  minute old, waiting up to 5 seconds. A stack torn down days before used to
  read `up · 5d ago`.
- Server: a server whose process is gone is no longer counted as running.

- Scenarios and previews: a library that a dependency's build hook builds now
  loads in a checkout where `flutter test` has never run, such as a fresh clone
  or the base side of `fw compare`. A run installs the libraries in
  `build/native_assets/<os>/` with a `native_assets.json`, as `flutter test`
  does, because some packages open their library from there under a test.

- Renders: a document can be made of designed pages. `RenderContext.addPage`
  captures a widget as one page of a `pw.Document`, scaled to the page format,
  and the pages share their fonts and images. See
  [A document of designed pages](doc/renders.md#a-document-of-designed-pages).
- Renders: PDF and SVG text uses the font file of its own weight. A light or a
  medium weight used to come out regular or bold.
- Renders: `EncodedMemoryImage` puts a JPEG into a PDF as it is. A photo used
  to go in as its pixels, several megabytes each.
- Renders: the images a widget loads are waited for before it is captured.
- Renders: a PDF now matches what Flutter draws in more places. Translucent
  colours keep their alpha, a translucent layer is drawn as one transparency
  group, corners rounder than their box are scaled down, and text lands where
  Flutter placed each character, kerning included. An effect seen through a
  clip is rasterized only where it shows, and stored as a JPEG when it is
  opaque.
- Renders: a picture that is partly see-through keeps its colours in a PDF. Its
  soft edges and shadows used to come out too dark, as a dark line around a
  cut-out photo.
- Renders: a renderer in a `RenderPool` no longer keeps the images of every
  render it served. Its memory used to grow by each decoded photo.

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
