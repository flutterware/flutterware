@Tags(['slow'])
@Timeout(Duration(minutes: 4))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutterware_app/src/embedder/build_directory.dart';
import 'package:flutterware_app/src/store/frame_runner.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../support/lock_holder.dart';

/// Store frames composed the way an export composes them: in a
/// `flutter_tester` spawned by [StoreFrameRunner].
///
/// `test/store/` in the root package covers the composing itself, under
/// `flutter test`. Two things only exist here. `flutter test` answers asset
/// reads from Dart, inside the test's own zone, where this guest asks the
/// engine, so a frame that waits forever for its logo passes there. And the
/// generated entrypoint is only compiled here.
void main() {
  var packageRoot = p.join(
    Directory.current.parent.path,
    'fixtures',
    'probe_app',
  );
  late Directory out;
  late StoreFrameRunner runner;

  setUp(() {
    out = Directory.systemTemp.createTempSync('fw_store_frames');
    runner = StoreFrameRunner(
      packageRoot: packageRoot,
      flutterSdkRoot: Platform.environment['FLUTTER_ROOT']!,
      frameFile: 'tool/store/asset_probe_frame.dart',
    );
  });

  tearDown(() async {
    await runner.dispose();
    debugReleaseBuildLanes();
    out.deleteSync(recursive: true);
  });

  String fileOf(String slug) => p.join(out.path, '$slug.png');

  /// The pixel of [slug]'s image at [x], [y], as `rrggbb`.
  String pixel(String slug, int x, int y) {
    var it = img
        .decodePng(File(fileOf(slug)).readAsBytesSync())!
        .getPixel(x, y);
    return [
      for (var channel in [it.r, it.g, it.b])
        channel.toInt().toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  /// One slide per name. What each draws is in the fixture's frame.
  Future<Map<String, Object?>> compose(List<String> slugs) => runner.compose([
    for (var (index, slug) in slugs.indexed)
      {
        'set': [for (var _ in slugs) null],
        'out': fileOf(slug),
        'slug': slug,
        'index': index + 1,
        'total': slugs.length,
        'locale': 'en',
        'device': 'iphone-13',
        'canvasWidth': 108,
        'canvasHeight': 216,
        'canvasRatio': 1.0,
      },
  ], manifestPath: p.join(out.path, 'frames.json'));

  test('a frame that draws assets is composed with them', () async {
    var slugs = ['asset', 'two-assets', 'background', 'vector', 'plain'];
    var reply = await compose(slugs);

    expect(reply['failures'], isNull);
    expect(reply['written'], [for (var slug in slugs) fileOf(slug)]);
    // Looked at, because a frame captured before its logo arrived is written
    // too: it is the same file with a hole in it.
    const logoBlue = '2196f3';
    expect(pixel('asset', 54, 108), logoBlue);
    expect(pixel('two-assets', 54, 54), logoBlue);
    expect(pixel('two-assets', 54, 162), logoBlue);
    expect(pixel('background', 54, 108), logoBlue);
    expect(pixel('vector', 54, 54), 'ffd54f');
    expect(pixel('plain', 54, 108), '00ff00');
  });

  test('an image that never loads fails alone, with a reason', () async {
    var reply = await compose(['stuck', 'missing', 'asset']);

    // What each says rather than how the reply files it.
    expect((reply['failures']! as Map).values, [
      'still loading after 10 seconds: NeverLoads',
      allOf(contains('unreadable image'), contains('not_there.png')),
    ]);
    expect(reply['written'], [fileOf('asset')]);
    expect(File(fileOf('stuck')).existsSync(), isFalse);
    expect(File(fileOf('missing')).existsSync(), isFalse);
  });

  test('a frame compiles when another process has the build lane', () async {
    var lane = p.join(packageRoot, StoreFrameRunner.buildDirectory);
    Directory(lane).createSync(recursive: true);
    await holdLock(
      p.join(lane, '${StoreFrameRunner.storeFramesProgramName}.lane'),
    );

    var reply = await compose(['plain']);

    expect(reply['failures'], isNull);
    expect(reply['written'], [fileOf('plain')]);
    // It really did build in a claim of its own, where the frame is a level
    // further up than from the usual directory.
    var claims = [
      for (var it in Directory(
        p.join(packageRoot, sessionBuildRoot),
      ).listSync())
        if (p.basename(it.path).startsWith('$pid-')) it,
    ];
    addTearDown(() {
      for (var claim in claims) {
        claim.deleteSync(recursive: true);
      }
    });
    expect(
      File(p.join(claims.single.path, 'store_frames.dart')).existsSync(),
      isTrue,
    );
  });
}
