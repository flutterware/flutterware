import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:flutterware/src/render/offscreen.dart';
import 'package:flutterware_render/src/driver.dart';
import 'package:image/image.dart' as img;

/// A resident guest runs on the plain binding, which never draws a frame:
/// the image cache lets an image go only in a post-frame callback, so
/// without the guest drawing one itself, every image a request decoded
/// would stay in memory for good. No `testWidgets` here: its binding pumps
/// frames, and would hide exactly this.
void main() {
  test(
    'a guest lets the images of a request go once it has answered',
    () async {
      WidgetsFlutterBinding.ensureInitialized();
      var live = 0;
      ui.Image.onCreate = (_) => live++;
      ui.Image.onDispose = (_) => live--;
      addTearDown(() {
        ui.Image.onCreate = null;
        ui.Image.onDispose = null;
      });

      var png = img.encodePng(
        img.Image(width: 32, height: 32)..clear(img.ColorRgb8(10, 120, 200)),
      );
      var mounted = OffscreenWidget.mount(
        Image(image: MemoryImage(png)),
        size: const Size(32, 32),
      );
      await mounted.settle();
      expect(mounted.imagesPending, 0);
      mounted.dispose();
      expect(live, isPositive, reason: 'the image cache holds what it decoded');

      forgetRequestImages();
      expect(live, 0);
    },
  );
}
