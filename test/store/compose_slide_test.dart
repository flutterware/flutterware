/// A slide goes through the compose pass like a screenshot: one job, one
/// image written, numbered in its place. What differs is that it has no
/// capture, so the frame is handed no image and draws all of it.
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:flutterware/src/store/frame_harness.dart';
import 'package:flutterware/store.dart';

/// A frame that draws a slide as a flat colour, and records what each shot it
/// built was handed.
class _SlideFrame extends StoreFrame {
  const _SlideFrame(super.shot);

  static final seen = <StoreShot>[];

  @override
  Widget build(BuildContext context) {
    seen.add(shot);
    return switch (shot.image) {
      null => const ColoredBox(color: Color(0xFF2C1B14)),
      var image => Image(image: image),
    };
  }
}

/// An 8×8 PNG.
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAbUlEQVR4nA3JQQEAMAgDMZzU'
    'CU7qpE5wgoKzgJst31QVKrpwkWKKLa6oEhItLCJGrDj9aNR04ybNNNtc/zAybWxixqw5/wgK'
    'HRwSJmy4/Bg09OAhwww73PxYtPTiJcssu9z+OHT04SPHHHvc8QAxxGhBeBRmJwAAAABJRU5E'
    'rkJggg==';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('flutterware_slides');
    _SlideFrame.seen.clear();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  /// One job per entry, as the export writes them: a slide has no `image`,
  /// and its place in every job's `set` is null.
  String manifestFor(List<(String, {bool slide})> shots) {
    String? source((String, {bool slide}) shot) =>
        shot.slide ? null : '${dir.path}/${shot.$1}';
    var path = '${dir.path}/frames.json';
    File(path).writeAsStringSync(
      jsonEncode([
        for (var (index, shot) in shots.indexed)
          {
            'image': ?source(shot),
            'set': [for (var it in shots) source(it)],
            'out': '${dir.path}/out/${shot.$1}',
            'slug': shot.$1.split('.').first.replaceFirst(RegExp(r'^\d+-'), ''),
            'index': index + 1,
            'total': shots.length,
            'locale': 'en',
            'device': 'iphone-13',
            'canvasWidth': 108,
            'canvasHeight': 216,
            'canvasRatio': 1.0,
          },
      ]),
    );
    return path;
  }

  test('a slide is composed with no image, in its place', () async {
    File('${dir.path}/02-menu.png').writeAsBytesSync(base64Decode(_png));

    var result = await composeStoreFrames(
      _SlideFrame.new,
      manifest: manifestFor([
        ('01-opening.png', slide: true),
        ('02-menu.png', slide: false),
        ('03-closing.png', slide: true),
      ]),
    );

    expect(result['written'], [
      '${dir.path}/out/01-opening.png',
      '${dir.path}/out/02-menu.png',
      '${dir.path}/out/03-closing.png',
    ]);
    expect(result.containsKey('failures'), isFalse);

    var bySlug = {for (var shot in _SlideFrame.seen) shot.slug: shot};
    expect(bySlug['opening']!.image, isNull);
    expect(bySlug['opening']!.index, 1);
    expect(bySlug['closing']!.index, 3);
    expect(bySlug['menu']!.image, isNotNull);
    // A neighbour that is a slide is null in the set too, so a panorama
    // reaching for it learns there is no screen there rather than painting a
    // hole.
    expect(bySlug['menu']!.set.map((it) => it == null), [true, false, true]);
    // The size its set's screens have, so a slide can be drawn at their scale.
    expect(bySlug['opening']!.imageSize, bySlug['menu']!.imageSize);
  });

  test('a frame that cannot draw a slide fails that one image', () async {
    File('${dir.path}/02-menu.png').writeAsBytesSync(base64Decode(_png));

    var result = await composeStoreFrames(
      PlainStoreFrame.new,
      manifest: manifestFor([
        ('01-opening.png', slide: true),
        ('02-menu.png', slide: false),
      ]),
    );

    expect(result['written'], ['${dir.path}/out/02-menu.png']);
    expect(
      result['failures'],
      containsPair(
        '${dir.path}/out/01-opening.png',
        contains('"opening" is a slide'),
      ),
    );
  });
}
