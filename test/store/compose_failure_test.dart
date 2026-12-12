/// A compose job whose capture will not decode must fail, not ship.
///
/// The precache the harness runs exists to stop a frame being captured with
/// the app's pixels missing from it. [precacheImage] completes its future
/// whether the decode worked or not, so for as long as nothing read its error
/// the check was only a wait: the job carried on, captured the hole, and the
/// export counted it as a screenshot. This drives the real
/// [composeStoreFrames] to hold the other behaviour in place.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:flutterware/src/store/frame_harness.dart';
import 'package:flutterware/store.dart';

/// The smallest frame there is: the app's own pixels, nothing around them.
class _BareFrame extends StoreFrame {
  const _BareFrame(super.shot);

  @override
  Widget build(BuildContext context) => Image(image: shot.image!);
}

/// A frame with a bug in it.
class _ThrowingFrame extends StoreFrame {
  const _ThrowingFrame(super.shot);

  @override
  Widget build(BuildContext context) => throw StateError('no headline');
}

/// A frame that draws a picture of its own, through a provider that reads it
/// on the real event loop.
class _OwnPictureFrame extends StoreFrame {
  const _OwnPictureFrame(super.shot);

  static late String picture;

  @override
  Widget build(BuildContext context) => Image.file(File(picture));
}

/// Two frames that fill the canvas with the capture: one with an `Image`, the
/// other with a background, which is not a widget the harness can find.
class _FillFrame extends StoreFrame {
  const _FillFrame(super.shot);

  @override
  Widget build(BuildContext context) => SizedBox.expand(
    child: Image(image: shot.image!, fit: BoxFit.fill),
  );
}

class _BackgroundFrame extends StoreFrame {
  const _BackgroundFrame(super.shot);

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      image: DecorationImage(image: shot.image!, fit: BoxFit.fill),
    ),
    child: const SizedBox.expand(),
  );
}

/// A frame that draws an image whose bytes never arrive, beside its capture,
/// for the first shot of the set.
class _StuckFrame extends StoreFrame {
  const _StuckFrame(super.shot);

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Expanded(child: Image(image: shot.image!)),
      if (shot.index == 1) const Expanded(child: Image(image: _NeverLoads())),
    ],
  );
}

class _NeverLoads extends ImageProvider<_NeverLoads> {
  const _NeverLoads();

  @override
  Future<_NeverLoads> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _NeverLoads key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(Completer<ImageInfo>().future);

  @override
  String toString() => 'NeverLoads';
}

/// A frame where two widgets each have a bug.
class _TwiceThrowingFrame extends StoreFrame {
  const _TwiceThrowingFrame(super.shot);

  @override
  Widget build(BuildContext context) =>
      const Column(children: [_Missing('no headline'), _Missing('no caption')]);
}

class _Missing extends StatelessWidget {
  const _Missing(this.what);

  final String what;

  @override
  Widget build(BuildContext context) => throw StateError(what);
}

/// An 8×8 PNG — a capture that decodes, to sit beside one that does not.
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAbUlEQVR4nA3JQQEAMAgDMZzU'
    'CU7qpE5wgoKzgJst31QVKrpwkWKKLa6oEhItLCJGrDj9aNR04ybNNNtc/zAybWxixqw5/wgK'
    'HRwSJmy4/Bg09OAhwww73PxYtPTiJcssu9z+OHT04SPHHHvc8QAxxGhBeBRmJwAAAABJRU5E'
    'rkJggg==';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('flutterware_compose'));
  tearDown(() => dir.deleteSync(recursive: true));

  /// Where the image of a job goes, which is what a failure is filed under.
  String outOf(String image) => '${dir.path}/out/$image';

  /// One job per entry of [images], each named for its file.
  String manifestFor(List<String> images) {
    var path = '${dir.path}/frames.json';
    File(path).writeAsStringSync(
      jsonEncode([
        for (var (index, image) in images.indexed)
          {
            'image': '${dir.path}/$image',
            'set': [for (var it in images) '${dir.path}/$it'],
            'out': outOf(image),
            'slug': image.split('.').first.replaceFirst(RegExp(r'^\d+-'), ''),
            'index': index + 1,
            'total': images.length,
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

  void writeGood(String name) =>
      File('${dir.path}/$name').writeAsBytesSync(base64Decode(_png));

  void writeBad(String name) =>
      File('${dir.path}/$name').writeAsStringSync('this is not a PNG');

  test('a capture that will not decode is reported, not written', () async {
    writeBad('01-broken.png');

    var result = await composeStoreFrames(
      _BareFrame.new,
      manifest: manifestFor(['01-broken.png']),
    );

    expect(
      result['written'],
      isEmpty,
      reason: 'a frame composed around a hole must not reach the tree',
    );
    expect(File('${dir.path}/out/01-broken.png').existsSync(), isFalse);
    expect(
      result['failures'],
      containsPair(outOf('01-broken.png'), contains('unreadable capture')),
    );
    // The path, so a person reading the failure knows which capture to look at
    // — the binding's own account of this is "Multiple exceptions (2) were
    // detected", which names no file at all.
    expect(
      result['failures'],
      containsPair(
        outOf('01-broken.png'),
        contains('${dir.path}/01-broken.png'),
      ),
    );
  });

  test('a capture that will not decode is not waited for', () async {
    // Its answer is in as soon as the decode fails. The image cache counts it
    // as loading for as long as it is there, though, so a job that went by
    // the count alone would hold a set with one bad capture for `imageWait`,
    // in every locale.
    writeBad('01-broken.png');

    var result = await composeStoreFrames(
      _BareFrame.new,
      manifest: manifestFor(['01-broken.png']),
      imageWait: const Duration(minutes: 5),
    );

    expect((result['failures']! as Map).values, [
      contains('unreadable capture'),
    ]);
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('a capture that is not there is reported the same way', () async {
    // Not a separate branch in the harness, and this is what says so: a read
    // that throws and a decode that throws leave by the same door.
    var result = await composeStoreFrames(
      _BareFrame.new,
      manifest: manifestFor(['01-absent.png']),
    );

    expect(result['written'], isEmpty);
    expect(
      result['failures'],
      containsPair(outOf('01-absent.png'), contains('unreadable capture')),
    );
  });

  test('one bad capture does not take the good ones with it', () async {
    writeGood('01-fine.png');
    writeBad('02-broken.png');
    writeGood('03-fine.png');

    var result = await composeStoreFrames(
      _BareFrame.new,
      manifest: manifestFor(['01-fine.png', '02-broken.png', '03-fine.png']),
    );

    expect(result['written'], [
      '${dir.path}/out/01-fine.png',
      '${dir.path}/out/03-fine.png',
    ]);
    expect((result['failures']! as Map).keys, [outOf('02-broken.png')]);
  });

  // Flutter draws a widget that threw as its error screen, and reports the
  // exception only when the job ends, after the capture. So the error screen
  // was written and counted as a screenshot.
  test('a frame that throws is reported, not written', () async {
    writeGood('01-fine.png');

    var result = await composeStoreFrames(
      _ThrowingFrame.new,
      manifest: manifestFor(['01-fine.png']),
    );

    expect(result['written'], isEmpty);
    expect(File('${dir.path}/out/01-fine.png').existsSync(), isFalse);
    expect(
      result['failures'],
      containsPair(outOf('01-fine.png'), contains('no headline')),
    );
  });

  // The test binding folds a second error into "Multiple exceptions (2) were
  // detected", which is no reason at all.
  test('a frame that throws twice is reported by its first error', () async {
    writeGood('01-fine.png');

    var result = await composeStoreFrames(
      _TwiceThrowingFrame.new,
      manifest: manifestFor(['01-fine.png']),
    );

    expect(result['written'], isEmpty);
    expect(result['failures'], {
      outOf('01-fine.png'): 'Bad state: no headline',
    });
  });

  // A scenario can capture one screen twice, so two images of a set can have
  // the same slug, and one can fail without the other.
  test('two images with the same name fail apart', () async {
    writeGood('01-menu.png');
    writeBad('02-menu.png');

    var result = await composeStoreFrames(
      _BareFrame.new,
      manifest: manifestFor(['01-menu.png', '02-menu.png']),
    );

    expect(result['written'], [outOf('01-menu.png')]);
    expect((result['failures']! as Map).keys, [outOf('02-menu.png')]);
  });

  test('a set that decodes reports no failures at all', () async {
    writeGood('01-fine.png');

    var result = await composeStoreFrames(
      _BareFrame.new,
      manifest: manifestFor(['01-fine.png']),
    );

    expect(result['written'], ['${dir.path}/out/01-fine.png']);
    expect(result.containsKey('failures'), isFalse);
  });

  test('a picture the frame reads for itself is waited for', () async {
    // `Image.file` starts its read inside the test's fake zone and needs both
    // clocks to finish it, as an asset read does in the program an export
    // runs. Waited for on the real clock alone, it never arrives.
    writeGood('01-fine.png');
    writeGood('logo.png');
    _OwnPictureFrame.picture = '${dir.path}/logo.png';

    var result = await composeStoreFrames(
      _OwnPictureFrame.new,
      manifest: manifestFor(['01-fine.png']),
    );

    expect(result.containsKey('failures'), isFalse);
    expect(result['written'], ['${dir.path}/out/01-fine.png']);
  });

  test('a capture drawn as a background is waited for', () async {
    writeGood('01-fine.png');
    var out = File('${dir.path}/out/01-fine.png');

    await composeStoreFrames(
      _FillFrame.new,
      manifest: manifestFor(['01-fine.png']),
    );
    var asImage = out.readAsBytesSync();
    // The second compose has to load it for itself.
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    out.deleteSync();
    await composeStoreFrames(
      _BackgroundFrame.new,
      manifest: manifestFor(['01-fine.png']),
    );

    expect(out.readAsBytesSync(), asImage);
  });

  test('an image that never loads fails alone, with a reason', () async {
    // The last shot is the half that matters: the image cache goes on
    // counting a load that never ends, and a job that waited for the one
    // before it would fail too.
    writeGood('01-stuck.png');
    writeGood('02-fine.png');

    var result = await composeStoreFrames(
      _StuckFrame.new,
      manifest: manifestFor(['01-stuck.png', '02-fine.png']),
      imageWait: const Duration(seconds: 1),
    );

    expect((result['failures']! as Map).values, [
      'still loading after 1 seconds: NeverLoads',
    ]);
    expect(result['written'], ['${dir.path}/out/02-fine.png']);
  });
}
