@Tags(['browser'])
@Timeout(Duration(minutes: 10))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutterware/comparison_report.dart';
import 'package:flutterware/plugins.dart';
import 'package:flutterware_app/src/comparison/pages_half.dart';
import 'package:flutterware_app/src/comparison/shot_cache.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../test/support/dart_executable.dart';
import '../test/support/stranger.dart';

/// The pages half over two checkouts of `fixtures/pages_site`: the base as
/// committed, and a head whose home page says something else.
void main() {
  late Directory scratch;
  late String base;
  late String head;
  late ShotCache cache;
  late PageBrowserLease browser;
  var dart = resolveDartExecutable();

  setUpAll(() async {
    scratch = Directory.systemTemp.createTempSync('pages_comparison_');
    base = await _checkout(p.join(scratch.path, 'base'), dart);
    head = await _checkout(p.join(scratch.path, 'head'), dart);
    var library = File(p.join(head, 'lib', 'pages_site.dart'));
    library.writeAsStringSync(
      library.readAsStringSync().replaceFirst(
        "const headline = 'Fresh coffee, every morning';",
        "const headline = 'Fresh coffee, all day long';",
      ),
    );
    cache = ShotCache(p.join(scratch.path, 'shots'));
    browser = PageBrowserLease(onProgress: print);
  });

  tearDownAll(() async {
    await browser.close();
    scratch.deleteSync(recursive: true);
  });

  PagesRunner runner({
    required String headRoot,
    required String baseRoot,
    List<String> args = const [],
    void Function(String line)? onProgress,
  }) => PagesRunner(
    spec: PagesPackageSpec(
      packagePath: '.',
      serve: ScriptRun('tool/pages_server.dart', args: args),
      inputs: const ['web/'],
    ),
    headRoot: headRoot,
    baseRoot: baseRoot,
    baseSha: 'base',
    cache: cache,
    dart: dart,
    browser: browser,
    onProgress: onProgress,
  );

  test(
    'reports the changed sample, the same ones and the failing one',
    () async {
      var result = await runner(headRoot: head, baseRoot: base).run();
      expect(result.note, isNull);
      var byId = {for (var item in result.items) item.id: item};
      expect(
        byId.keys,
        unorderedEquals([
          'site/home@phone',
          'site/home@computer',
          'site/about@phone',
          'site/about@computer',
          'site/broken@phone',
          'site/broken@computer',
          'email/welcome@email',
        ]),
      );

      for (var viewport in ['phone', 'computer']) {
        var home = byId['site/home@$viewport']!;
        expect(home.state, ComparedState.changed);
        expect(home.label, 'Site · Home · $viewport');
        expect(home.pixels!.changed, isTrue);
        expect(home.texts!.added, ['Fresh coffee, all day long']);
        expect(home.texts!.removed, ['Fresh coffee, every morning']);
        expect(home.tree!.significant, isTrue);

        expect(byId['site/about@$viewport']!.state, ComparedState.same);

        var broken = byId['site/broken@$viewport']!;
        expect(broken.state, ComparedState.failed);
        expect(broken.note, 'answered 500: The menu is unavailable.');
      }
      expect(byId['email/welcome@email']!.state, ComparedState.same);

      var home = byId['site/home@phone']!;
      expect(cache.meta(home.shots!.head)!.width, 390);
      expect(cache.readTree(home.shots!.head), isNotNull);
    },
  );

  test('skips a package nothing it reads changed, listing its rows', () async {
    var result = await runner(headRoot: head, baseRoot: head).run();
    expect(result.rendered, 0);
    expect(result.items, hasLength(7));
    expect(result.items.map((item) => item.state).toSet(), {
      ComparedState.skipped,
    });
  });

  test('an input outside the imports is enough to run it', () async {
    var changed = await _checkout(p.join(scratch.path, 'restyled'), dart);
    var style = File(p.join(changed, 'web', 'style.css'));
    style.writeAsStringSync(
      style.readAsStringSync().replaceFirst('#fbf7f0', '#e0f0ff'),
    );
    var result = await runner(headRoot: changed, baseRoot: base).run();
    expect(result.rendered, greaterThan(0));
    expect(result.because.keys.single, 'web/style.css differs');
    var about = result.items.firstWhere(
      (item) => item.id == 'site/about@phone',
    );
    expect(about.state, ComparedState.changed);
    expect(about.pixels!.changed, isTrue);
    expect(about.texts, isNull);
  });

  test('a pages script this branch does not have is a note', () async {
    var empty = Directory(p.join(scratch.path, 'empty'))..createSync();
    var result = await runner(headRoot: empty.path, baseRoot: base).run();
    expect(result.items, isEmpty);
    expect(
      result.note,
      "this checkout's pages command: tool/pages_server.dart does not exist",
    );
  });

  test(
    'a stranger on the same port of the other loopback is never asked',
    () async {
      var (:ours, :stranger) = await portBesideStranger();
      addTearDown(stranger.close);
      await ours.close(force: true);
      var empty = Directory(p.join(scratch.path, 'nothing'))..createSync();
      var result = await runner(
        headRoot: head,
        baseRoot: empty.path,
        args: ['${stranger.port}'],
      ).run();
      expect(result.note, isNull);
      expect(result.items, hasLength(7));
      var home = result.items.firstWhere(
        (item) => item.id == 'site/home@phone',
      );
      expect(
        jsonEncode(cache.readTree(home.shots!.head)),
        contains('Fresh coffee, all day long'),
      );
      expect(stranger.asked, isEmpty);
    },
  );

  test('a browser that dies stops the half, not the comparison', () async {
    var watch = Stopwatch()..start();
    var result = await runner(
      headRoot: head,
      baseRoot: base,
      onProgress: (line) {
        // Both sides of both home rows are in by then.
        if (line == 'pages: photographed 4 of 14') {
          unawaited(browser.browser.then((chrome) => chrome.crash()));
        }
      },
    ).run();
    expect(watch.elapsed, lessThan(const Duration(seconds: 30)));

    expect(result.note, contains('the browser stopped'));
    expect(result.note, contains('photographs were not taken'));
    var byId = {for (var item in result.items) item.id: item};
    expect(byId, hasLength(7));
    expect(byId['site/home@phone']!.state, ComparedState.changed);
    expect(byId['site/home@computer']!.state, ComparedState.changed);
    for (var id in ['site/about@phone', 'email/welcome@email']) {
      expect(byId[id]!.state, ComparedState.failed, reason: id);
      expect(
        byId[id]!.note,
        startsWith('not photographed: the browser stopped'),
      );
    }

    // The next comparison starts a browser of its own.
    var again = await runner(headRoot: head, baseRoot: base).run();
    expect(again.note, isNull);
    expect(
      again.items.firstWhere((item) => item.id == 'site/about@phone').state,
      ComparedState.same,
    );
  });

  test('a browser that stops answering is stopped by the deadlines', () async {
    var watch = Stopwatch()..start();
    var result = await runner(
      headRoot: head,
      baseRoot: base,
      onProgress: (line) {
        if (line == 'pages: photographed 4 of 14') {
          unawaited(browser.browser.then((chrome) => chrome.freeze()));
        }
      },
    ).run();
    expect(watch.elapsed, lessThan(const Duration(seconds: 90)));
    expect(result.note, contains('it stopped answering'));
    var about = result.items.firstWhere(
      (item) => item.id == 'site/about@phone',
    );
    expect(about.state, ComparedState.failed);
    expect(about.note, startsWith('not photographed: the browser stopped'));
  });

  test('a branch that adds pages compares them against nothing', () async {
    var empty = Directory(p.join(scratch.path, 'none'))..createSync();
    var result = await runner(headRoot: head, baseRoot: empty.path).run();
    expect(result.note, isNull);
    expect(result.items.map((item) => item.state).toSet(), {
      ComparedState.added,
    });
  });
}

/// The fixture, copied to [path] and resolved there on its own.
Future<String> _checkout(String path, String dart) async {
  var fixture = p.normalize(
    p.join(Directory.current.path, '..', 'fixtures', 'pages_site'),
  );
  for (var entity in Directory(fixture).listSync(recursive: true)) {
    var relative = p.relative(entity.path, from: fixture);
    if (relative.startsWith('.dart_tool') || entity is! File) continue;
    var target = File(p.join(path, relative));
    target.parent.createSync(recursive: true);
    entity.copySync(target.path);
  }
  var pubspec = File(p.join(path, 'pubspec.yaml'));
  pubspec.writeAsStringSync(
    pubspec
        .readAsStringSync()
        .replaceFirst('resolution: workspace\n', '')
        .replaceFirst(RegExp(r'dev_dependencies:\n(  .*\n)+'), ''),
  );
  var resolved = await Process.run(dart, [
    'pub',
    'get',
    '--offline',
  ], workingDirectory: path);
  if (resolved.exitCode != 0) {
    throw StateError('pub get failed in $path:\n${resolved.stderr}');
  }
  return path;
}
