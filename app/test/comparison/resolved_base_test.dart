@TestOn('!windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutterware_app/src/comparison/base_checkout.dart';
import 'package:flutterware_app/src/comparison/resolved_base.dart';
import 'package:flutterware_app/src/utils/flutter_sdk.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// The base of a branch that moves Flutter: resolved with the Flutter it
/// pins, or refused in words that name both.
void main() {
  late Directory root;
  late String repo;
  late String cache;
  late String versions;
  late File log;
  late String sha;

  Future<String> git(List<String> args) async {
    var result = await Process.run('git', ['-C', repo, ...args]);
    if (result.exitCode != 0) {
      throw StateError('git ${args.join(' ')}: ${result.stderr}');
    }
    return (result.stdout as String).trim();
  }

  void pin(String version) =>
      File(p.join(repo, '.fvmrc')).writeAsStringSync('{"flutter": "$version"}');

  /// A Flutter installed beside the others, whose `flutter` writes its
  /// version and arguments to [log] — and, when it [refuses], fails as pub
  /// does on a pubspec that requires another SDK.
  FlutterSdkPath install(String version, {bool refuses = false}) {
    var at = p.join(versions, version);
    File(p.join(at, 'bin', 'dart')).createSync(recursive: true);
    File(p.join(at, 'bin', 'cache', 'flutter.version.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({'frameworkVersion': version}));
    var flutter = File(p.join(at, 'bin', 'flutter'))
      ..writeAsStringSync(
        '#!/bin/sh\n'
        'echo "$version \$*" >> "${log.path}"\n'
        '${refuses ? 'echo "The current Flutter SDK version is $version. '
                  'Because repo requires another Flutter SDK version, '
                  'version solving failed." >&2\nexit 1\n' : 'exit 0\n'}',
      );
    Process.runSync('chmod', ['+x', flutter.path]);
    return FlutterSdkPath(at);
  }

  setUp(() async {
    root = Directory.systemTemp.createTempSync('fw_resolved_base');
    var real = root.resolveSymbolicLinksSync();
    repo = p.join(real, 'repo');
    cache = p.join(real, 'bases');
    versions = p.join(real, 'fvm', 'versions');
    log = File(p.join(real, 'flutter.log'))..createSync();
    Directory(repo).createSync();
    await git(['init', '-q', '-b', 'main']);
    await git(['config', 'user.email', 'test@example.com']);
    await git(['config', 'user.name', 'Test']);
    pin('1.0.0');
    await git(['add', '.']);
    await git(['commit', '-q', '-m', 'base']);
    sha = await git(['rev-parse', 'HEAD']);
    // The branch moves Flutter; the comparison runs on what it pins.
    pin('2.0.0');
  });

  tearDown(() => root.deleteSync(recursive: true));

  List<String> calls() => log.readAsLinesSync();

  test('a base that pins another Flutter is resolved with it', () async {
    var running = install('2.0.0', refuses: true);
    var pinned = install('1.0.0');

    var base = await ResolvedBase.ensure(
      repoRoot: repo,
      sha: sha,
      running: running,
      cacheRoot: cache,
    );

    expect(calls(), ['1.0.0 pub get']);
    expect(base.sdk.sdk, pinned);
    expect(base.sdk.isOther, isTrue);
    expect(ResolvedBase.resolvedWith(base.checkout.path), pinned.root);
  });

  test('a base that pins the running Flutter is resolved with it', () async {
    pin('1.0.0');
    var running = install('1.0.0');

    var base = await ResolvedBase.ensure(
      repoRoot: repo,
      sha: sha,
      running: running,
      cacheRoot: cache,
    );

    expect(calls(), ['1.0.0 pub get']);
    expect(base.sdk.isOther, isFalse);
  });

  test('without it installed, the refusal names both and what to install '
      'where', () async {
    var running = install('2.0.0', refuses: true);

    Object? error;
    try {
      await ResolvedBase.ensure(
        repoRoot: repo,
        sha: sha,
        running: running,
        cacheRoot: cache,
      );
    } on BaseCheckoutError catch (e) {
      error = e;
    }

    expect(
      '$error',
      allOf(
        startsWith(
          'The base pins Flutter 1.0.0 in .fvmrc, and flutterware runs on '
          'Flutter 2.0.0, with no Flutter 1.0.0 installed beside it in '
          '$versions. On Flutter 2.0.0, pub get failed in the base checkout. '
          'Install Flutter 1.0.0 there (`fvm install 1.0.0`), and the base '
          'is rendered with it.',
        ),
        contains('version solving failed'),
      ),
    );
    // Nothing half-resolved is left for the next comparison to trust.
    expect(BaseCheckout.isReady(sha, cacheRoot: cache), isFalse);
  });

  test('a base resolved with another Flutter than it gets now is resolved '
      'again, once', () async {
    // The base resolves with the running Flutter while its own is not
    // installed, as a base with a loose constraint does.
    var running = install('2.0.0');
    await ResolvedBase.ensure(
      repoRoot: repo,
      sha: sha,
      running: running,
      cacheRoot: cache,
    );
    expect(calls(), ['2.0.0 pub get']);

    var pinned = install('1.0.0');
    var again = await ResolvedBase.ensure(
      repoRoot: repo,
      sha: sha,
      running: running,
      cacheRoot: cache,
    );
    await ResolvedBase.ensure(
      repoRoot: repo,
      sha: sha,
      running: running,
      cacheRoot: cache,
    );

    expect(calls(), ['2.0.0 pub get', '1.0.0 pub get']);
    expect(again.checkout.created, isFalse);
    expect(again.sdk.sdk, pinned);
    expect(ResolvedBase.resolvedWith(again.checkout.path), pinned.root);
  });
}
