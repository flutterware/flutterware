import 'package:flutterware/plugins.dart';
import 'package:test/test.dart';

void main() {
  const app = Pkg('app');

  Map<String, Object?> configOf(AssetsPackage package) {
    late String emitted;
    Flutterware.configure(
      (fw) => fw.use(Assets(packages: [package])),
      emit: (line) => emitted = line,
    );
    return PluginManifest.parse(emitted).plugins.single.config;
  }

  test('a package with no output carries the default folder', () {
    expect(configOf(AssetsPackage(app))['packages'], [
      {'path': 'app', 'directory': 'assets'},
    ]);
  });

  test('a package with an output carries both', () {
    expect(
      configOf(
        AssetsPackage(app, directory: 'res', output: 'lib/src/res.g.dart'),
      )['packages'],
      [
        {'path': 'app', 'directory': 'res', 'output': 'lib/src/res.g.dart'},
      ],
    );
  });

  group('refuses', () {
    for (var (directory, output) in [
      ('', null),
      ('.', null),
      ('../shared', null),
      ('/abs/assets', null),
      ('assets', 'lib/assets.txt'),
      ('assets', '../lib/assets.g.dart'),
      ('assets', 'assets/assets.g.dart'),
    ]) {
      test('directory "$directory" with output "$output"', () {
        expect(
          () => configOf(
            AssetsPackage(app, directory: directory, output: output),
          ),
          throwsStateError,
        );
      });
    }
  });
}
