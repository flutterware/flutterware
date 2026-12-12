# Store screenshots

Make the images for your App Store and Google Play listings from your
[scenarios](scenarios.md): every store, every display size, every language, in
one command. The design around the app is a Flutter widget you write, so it can
do anything Flutter can draw.

![Four finished App Store images from the demo: a headline over a leaning
phone on each, one of the app's own widgets lifted out of the screen, and one
continuous scene running behind all four](https://raw.githubusercontent.com/flutterware/flutterware/media/v0.7.0/store-strip.webp)

These are the first four images the demo exports for the 6.9" iPhone slot.
The card held out in front of each phone is the app's own widget, drawn again
at the canvas's scale in the listing's language, and the hills behind them are
one drawing, split across the set.

## How it works

1. Your scenarios name the screens worth showing, with `shot: Shot('Menu')`.
2. `tool/flutterware.dart` says which stores you ship to and in which languages.
3. `fw run store export` runs those scenarios once per store device and
   language, draws your frame around each named shot, and writes the images at
   the exact size each store asks for.

The export lands in a folder that `fastlane deliver` and `fastlane supply` read
as it is.

## Turn it on

```dart
// tool/flutterware.dart
fw.use(
  StoreShots(
    apps: [
      StoreShotsApp(
        app,
        file: 'test/scenarios/mobile/shop_test.dart',
        tag: 'store',
        frame: 'lib/store_frame.dart',
        listings: [
          Listing.appStore(locales: {'en': 'en-US', 'fr': 'fr-FR'}),
          Listing.play(locales: {'en': 'en-US', 'fr': 'fr-FR'}),
        ],
      ),
    ],
  ),
);
```

- `file` is the scenario file (or folder) the shots come from. Shots are
  numbered in the order they're captured, so this file is where the order of
  your listing is decided. Leave it out and every scenario in the package runs,
  which is rarely the story you want to tell.
- `tag` keeps only shots carrying that tag, like `Shot('Home', tags: ['store'])`.
  It's how a screen from a long scenario gets into the listing without
  rewriting anything.
- `locales` maps your app's language to the store's name for it. The two
  don't always match, so you write both.
- `frame` is optional; see below.

## The sizes are the stores'

You never type a pixel size. Each listing brings its own:

| Store | Slot | Rendered as | Image |
|---|---|---|---|
| App Store | iPhone 6.9" | iPhone 16 Pro Max | 1320×2868 |
| App Store | iPhone 6.5" | iPhone 12 Pro Max | 1284×2778 |
| App Store | iPad 13" | iPad Pro 13" | 2064×2752 |
| Google Play | Phone | a 20:9 Android phone | 1080×2160 |
| Google Play | 10" tablet | an Android tablet | 1600×2560 |

Apple scales these to its smaller slots. It needs one iPhone set: 6.5" is
required when there is no 6.9", and App Store Connect does not always offer the
6.9" slot, so both are exported. Google Play needs one extra step:
it refuses images taller than twice their width, and modern Android phones are
taller than that. So a Play phone image is always a composition, with the real
phone screen placed on a 2:1 canvas. If you don't declare a frame, that one set
gets a plain default frame and the others keep the app's own pixels.

`Listing.appStore(classes: …)` and `Listing.play(classes: …)` narrow the slots
if you don't ship to all of them.

## Write a frame

A frame is a widget that receives one shot and draws the image around it:

```dart
// lib/store_frame.dart
import 'package:material_ui/material_ui.dart';
import 'package:flutterware/store.dart';

StoreFrame storeFrame(StoreShot shot) => CoffeeStoreFrame(shot);

class CoffeeStoreFrame extends StoreFrame {
  const CoffeeStoreFrame(super.shot, {super.key});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: shot.canvas.logicalWidth,
      height: shot.canvas.logicalHeight,
      child: Stack(
        children: [
          Positioned.fill(child: ColoredBox(color: Color(0xFF2C1B14))),
          if (shot.image case var screen?)
            Positioned(
              left: 24,
              right: 24,
              bottom: 0,
              child: Image(image: screen),
            ),
        ],
      ),
    );
  }
}
```

The file must export a top-level `storeFrame`. The `StoreShot` it gets carries:

- `image`: the app's screen for this shot, and `set`: every screen in the set.
  Both hold null for a [slide](#slides-with-no-app-screen).
- `index` and `total`: where this image sits in the listing.
- `slug` (like `order-placed`), `locale` and `device`: enough to pick a
  headline per shot and per language.
- `canvas`: the size to fill, in the same logical pixels the app was laid out
  in, so a 16pt caption looks like one.
- `panoramaWidth` and `panoramaOffset`: draw one background as wide as the
  whole set, shift it by the offset, and consecutive images join up exactly.

The demo's [frame](../examples/brewline/lib/store_frame.dart) uses all of
this: a phone body with the status bar `StatusChrome` draws, a headline read
from a per-language file, one of the app's own widgets lifted out of each
screen, and a scene continuing from one image to the next.

## Slides with no app screen

Some images in a listing show nothing of the app: an opening slide with your
logo and tagline, a page of photos, a closing slide naming the platforms. Put
each one in the scenario where it goes, with `s.slide`:

```dart
scenario('Store listing', (s) async {
  await s.slide('Opening', tags: ['store']);
  await s.pumpWidget(const ShopApp(), shot: Shot('Menu', tags: ['store']));
  await s.tap('Cappuccino', shot: Shot('Drink', tags: ['store']));
  await s.slide('Photos', tags: ['store']);
  await s.slide('Closing', tags: ['store']);
});
```

A slide is numbered and named like a shot, so this set is `01-opening.png`,
`02-menu.png`, `03-drink.png`, `04-photos.png` and `05-closing.png`, in that
order. `tag` keeps or drops a slide the same way it does a shot. A slide takes
no picture, so it costs nothing to run.

Your frame draws all of a slide. It gets a `StoreShot` whose `image` is null,
and picks what to draw from its `slug`:

```dart
@override
Widget build(BuildContext context) => switch (shot.image) {
  null => switch (shot.slug) {
    'opening' => OpeningSlide(shot),
    'photos' => PhotosSlide(shot),
    _ => ClosingSlide(shot),
  },
  var screen => PhoneOnGround(shot, screen),
};
```

Draw your logo and photos with `Image.asset`, as you do in the app. The export
waits for every picture your frame draws. If one has not loaded after 10
seconds, that image is not written and counts as a failed frame, and the rest
of the set is exported.

In `shot.set`, a slide's place is null too. `DefaultStoreFrame` draws a slide
as its background with the `headline` in the middle, so a frame that uses it
for screens can use it for slides as well.

An app that declares no `frame` cannot export slides: the export stops and
names them, because nothing would draw on them. A slide has nothing under
`unframed/`, and the manifest lists it in `images`, in its place, and again in
`slides`.

## Export and look

```shell
fw run store export                          # everything declared
fw run store export --listing=play --locale=fr
fw run store open                            # the output folder, in your file manager
```

The images go to `build/flutterware/store/<app>/`, in fastlane's layout:
`ios/<locale>/` for the App Store and `android/<locale>/images/phoneScreenshots/`
for Play. The app's unframed pixels are kept beside them under `unframed/`.
Set `output:` on the app to write somewhere else, and
`layout: StoreLayout.plain` for a layout without fastlane's folder names.

![The store panel: the demo's App Store and Google Play rows, five finished
images each](https://raw.githubusercontent.com/flutterware/flutterware/media/v0.7.0/store.webp)

The **Store** panel shows the last export: one row per store slot, in listing
order, for the language picked at the top. A set with more images than the
store accepts (ten per slot on the App Store, eight on Play) is shown in full,
with the extra ones marked.

![A listing previewed the way the App Store shows it: the app's name and
description above the demo's five images](https://raw.githubusercontent.com/flutterware/flutterware/media/v0.7.0/store-listing.webp)

**Preview listing** shows a set the way the store page will: the images in a
row, under the app's name and description.

### When an image is missing

If your frame throws on a shot, or a picture it draws cannot be read or does
not load in time, that image is not written and the others are. The export says
which image and why:

```json
"images": ["01-menu.png", "03-order-placed.png"],
"framesFailed": 1,
"frameFailures": {
  "02-drink.png": "Bad state: no headline for fr"
}
```

The **Store** panel shows the first error when the export ends, and each set
lists its own. To try one image again after a fix, run
`fw run store export --shot=drink`.

`frameFailures` is also in the manifest, `.store/manifest.json` in the app's
output folder. A script can read it with `StoreShotsReport.read` from
`package:flutterware/store_report.dart`, for example to stop an upload when an
image is missing.

## Reference

[`flutterware.store` in the capabilities reference](../docs/capabilities.md#flutterwarestore).
