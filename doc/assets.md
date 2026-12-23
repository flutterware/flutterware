# Assets

What your app's asset bundle contains once it's built: every file your
pubspec declares, what your dependencies add, how much each weighs, and which
screen densities exist for each image.

## Turn it on

```dart
// tool/flutterware.dart
fw.use(Assets(packages: [.new(app)]));
```

`AssetsPackage.each([...])` declares several packages at once.

Give a package an `output` and flutterware also writes a getter for every file
in it (see [Getters](#getters)):

```dart
fw.use(Assets(packages: [.new(app, output: 'lib/src/assets.g.dart')]));
```

## In the studio

The tree lists your own assets first, then what each dependency adds
(`package:…`), with sizes at every level. Pick a folder for a grid of its
files, or a file to see its densities, what the file itself says (an image's
pixel size, for instance) and the Dart code that loads it.

The list is what the bundle resolves to, not what's on disk: a file nothing
declares isn't in it, and a declaration that matches nothing is reported.

## Audit

```shell
fw run assets audit
```

Checks the bundle without running the app and reports:

- declarations that resolve to nothing,
- files a directory declaration doesn't reach (subfolders aren't included by
  Flutter unless declared, which `generate` does for you),
- images larger than anything that draws them,
- the total weight of the bundle.

## Getters

Code reaches each file through a getter instead of a path written as a string.
Declare where the Dart file goes:

```dart
// tool/flutterware.dart
fw.use(Assets(packages: [.new(app, output: 'lib/src/assets.g.dart')]));
```

Then run:

```shell
fw run assets generate
```

It reads every file under `assets/`, at any depth, and writes
`lib/src/assets.g.dart`. Set `directory:` on the package to read another
folder.

```dart
import 'src/assets.g.dart';

Image(image: assets.icons.navbar.home)
SvgPicture.asset(assets.logo.path)
rootBundle.loadString(assets.i18n.en)
const TextStyle(fontFamily: FontFamilies.dmSans)
```

What each getter returns:

- An image (`.png`, `.jpg`, `.gif`, `.webp` and the like) is an `ImageAsset`:
  an `ImageProvider`, so it goes wherever one does, with `path`, `width` and
  `height` read from the file.
- An SVG is a `VectorAsset` with `path`, `width` and `height`, from its `width`
  and `height` attributes or its `viewBox`.
- Any other file is its path, as a `String`. So is an image whose size can't be
  read, such as an `.ico`.
- A folder is a getter too, so the path to a file reads like the folders.
- Each family under `fonts:` in the pubspec is a constant in `FontFamilies`,
  which works in a `const TextStyle`.

A getter is named after its file in camel case: `navbar_home.png` is
`navbarHome`, `logo@2x.png` is `logo2x`, `HTMLParser.json` is `htmlParser`. A
name Dart doesn't allow, or one that starts with a digit, gets a `$` in front:
`$default`, `$3dView`. Two files whose names differ only by their extension
keep it: `logoPng` and `logoSvg`.

Left out: hidden files, files git ignores, and density folders such as `2.0x/`.
Flutter finds a density variant on its own when the app loads the file beside
it.

The getters don't depend on how a file reaches the app. If flutterware ships
assets another way one day, as Dart data assets for instance, this file changes
and your code doesn't. Keep it that way by reading `path`, `width` and
`height` rather than what `ImageAsset` inherits from `AssetImage`.

### The pubspec

Flutter doesn't include subfolders: `- assets/` ships the files directly in
`assets/` and nothing below it. So `generate` also writes one line per folder
under `flutter: assets:`, between two comments:

```yaml
flutter:
  assets:
    - shorebird.yaml
    # Begin: written by `fw run assets generate`
    - assets/
    - assets/fonts/OFL.txt
    - assets/icons/
    - assets/icons/navbar/
    # End: written by `fw run assets generate`
  fonts:
    - family: DMSans
      fonts:
        - asset: assets/fonts/DMSans-Regular.ttf
```

The first run adds the two comments. After that it rewrites only the lines
between them. Run it again after adding, moving or renaming a file or a folder.

- A folder that holds font files gets no line of its own. Its other files are
  listed one by one. Fonts ship through `fonts:`, which you keep writing by
  hand, with their weights and styles. A font file that no family names isn't
  in the app, so it gets no getter: `generate` lists it under `unshippedFonts`.
- Entries outside the two comments are yours and stay as they are: single
  files, `transformers:`, `flavors:`. A folder you declare there isn't written
  again between the comments, and its files still get getters.
- Keep a file meant for one flavor outside the folder `generate` reads. Every
  file in that folder ships in every flavor, Flutter refuses a file declared
  twice with different flavors, and the asset list in the studio doesn't read
  `flavors:`.

A package that doesn't depend on Flutter, such as a server, gets the getters
and no pubspec lines. Its `ImageAsset` holds the path and the size in whole
pixels.

### In CI

```shell
fw run assets generate --check=true
```

writes nothing, and exits 1 when the Dart file or the pubspec isn't up to date.
A second run of `generate` changes nothing, so running it and then
`git diff --exit-code` works too.

## From the command line or an agent

```shell
fw run assets list
fw run assets list --dependencies=true
fw run assets describe --asset=assets/images/logo.png
fw run assets generate
fw run assets generate --package=app --check=true
```

## Reference

[`flutterware.assets` in the capabilities reference](../docs/capabilities.md#flutterwareassets).
