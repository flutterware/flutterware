@Tags(['slow'])
@Timeout(Duration(minutes: 8))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutterware_app/src/comparison/base_checkout.dart';
import 'package:flutterware_app/src/previews/asset_bundle.dart';
import 'package:flutterware_app/src/scenarios/runner.dart';
import 'package:path/path.dart' as p;

/// A scenario that calls into a library a dependency's build hook compiles,
/// where the dependency opens that library by the path in the manifest
/// `flutter test` installs. Run where no `flutter test` ever ran: a fresh
/// clone, and the base side of a comparison, which is one by construction.
///
/// `fixtures/code_asset` is copied out of the workspace and resolved on its
/// own, so neither checkout shares a `.dart_tool` or a `build` with anything.
void main() {
  test(
    'a hook-built library loads in a fresh checkout and in a base',
    () async {
      var flutterRoot = Platform.environment['FLUTTER_ROOT']!;
      var dart = p.join(
        flutterRoot,
        'bin',
        'cache',
        'dart-sdk',
        'bin',
        Platform.isWindows ? 'dart.exe' : 'dart',
      );
      var repoRoot = Directory.current.parent.path;
      var temp = Directory.systemTemp.createTempSync('fw_code_asset');
      addTearDown(() => temp.deleteSync(recursive: true));

      var repo = p.join(temp.path, 'repo');
      _copyFixture(p.join(repoRoot, 'fixtures', 'code_asset'), repo);
      File(p.join(repo, 'app', 'pubspec_overrides.yaml')).writeAsStringSync(
        'dependency_overrides:\n'
        '  flutterware:\n'
        '    path: ${repoRoot.replaceAll(r'\', '/')}\n',
      );
      File(p.join(repo, '.gitignore'))
          .writeAsStringSync('.dart_tool/\nbuild/\n');
      await _git(repo, ['init', '-b', 'main']);
      await _git(repo, ['config', 'user.email', 'test@example.com']);
      await _git(repo, ['config', 'user.name', 'Test']);
      await _git(repo, ['add', '.']);
      await _git(repo, ['commit', '-m', 'fixture']);
      var sha = await _git(repo, ['rev-parse', 'HEAD']);

      Future<void> resolve(String checkout) async {
        var result = await Process.run(dart, [
          'pub',
          'get',
          '--offline',
        ], workingDirectory: p.join(checkout, 'app'));
        if (result.exitCode != 0) {
          fail('pub get failed in $checkout:\n${result.stderr}');
        }
      }

      Future<void> expectSumRuns(String checkout) async {
        var packageRoot = p.join(checkout, 'app');
        expect(
          Directory(p.join(packageRoot, 'build')).existsSync(),
          isFalse,
          reason: 'a checkout no test has run in',
        );
        var runner = ScenarioRunner(
          packageRoot: packageRoot,
          directory: 'test/scenarios',
          flutterSdkRoot: flutterRoot,
        );
        var outDir = p.join(temp.path, 'out', p.basename(checkout));
        try {
          var report = await runner.run(outDir: outDir);
          var scenarios = (report['scenarios']! as List)
              .cast<Map<String, Object?>>();
          expect([for (var s in scenarios) s['name']], ['Sum']);
          expect(scenarios.single['ok'], isTrue, reason: '${scenarios.single}');
        } finally {
          await runner.dispose();
        }
        expect(
          File(
            p.join(
              flutterTestNativeAssetsDirectory(packageRoot),
              'native_assets.json',
            ),
          ).existsSync(),
          isTrue,
        );
      }

      await resolve(repo);
      await expectSumRuns(repo);

      var base = await BaseCheckout.ensure(
        repoRoot: repo,
        sha: sha,
        cacheRoot: p.join(temp.path, 'bases'),
        resolve: resolve,
      );
      await expectSumRuns(base.path);
    },
  );
}

void _copyFixture(String from, String to) {
  for (var entity in Directory(from).listSync(recursive: true)) {
    var relative = p.relative(entity.path, from: from);
    if (entity is! File ||
        p
            .split(relative)
            .any((part) => part == '.dart_tool' || part == 'build')) {
      continue;
    }
    var target = File(p.join(to, relative))..parent.createSync(recursive: true);
    var name = p.basename(relative);
    if (name == 'pubspec.yaml') {
      target.writeAsStringSync(
        entity.readAsStringSync().replaceFirst('resolution: workspace\n', ''),
      );
    } else if (name != 'pubspec_overrides.yaml') {
      entity.copySync(target.path);
    }
  }
}

Future<String> _git(String repo, List<String> args) async {
  var result = await Process.run('git', ['-C', repo, ...args]);
  if (result.exitCode != 0) {
    throw StateError('git ${args.join(' ')}: ${result.stderr}');
  }
  return (result.stdout as String).trim();
}
