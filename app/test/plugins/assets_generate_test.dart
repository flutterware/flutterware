import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutterware/plugins.dart';
// ignore: implementation_imports
import 'package:flutterware/src/log_client.dart';
import 'package:flutterware_app/src/assets/generate/pubspec_assets.dart';
import 'package:flutterware_app/src/context.dart';
import 'package:flutterware_app/src/plugins/native/assets_core.dart';
import 'package:flutterware_app/src/plugins/native/assets_results.dart';
import 'package:flutterware_app/src/plugins/plugin_host.dart';
import 'package:flutterware_app/src/session/job.dart';
import 'package:flutterware_app/src/shell/workspace.dart';
import 'package:flutterware_app/src/shell/worktree.dart';
import 'package:flutterware_app/src/utils/flutter_sdk.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

/// `generate`, reached by name through `invoke` as `fw` and an agent reach it.
void main() {
  late Directory root;

  AssetsCore core({
    List<Map<String, Object?>> packages = const [
      {'path': '.', 'directory': 'assets', 'output': 'lib/src/assets.g.dart'},
    ],
  }) {
    var worktree = Worktree(path: root.path);
    return AssetsCore(
      PluginHost(
        id: assetsPluginId,
        label: 'Assets',
        worktree: worktree,
        workspace: Workspace(
          root: worktree.path,
          declared: [
            for (var package in packages) Pkg(package['path']! as String),
          ],
          discovered: [
            for (var package in packages) package['path']! as String,
          ],
          appContext: AppContext(logger: LogClient.print()),
          flutterSdk: FlutterSdkPath('/tmp/flutter'),
        ),
        config: {'packages': packages},
      ),
    );
  }

  void write(String relative, List<int> content) {
    var file = File(p.join(root.path, relative));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(content);
  }

  void writeText(String relative, String content) =>
      write(relative, content.codeUnits);

  String read(String relative) =>
      File(p.join(root.path, relative)).readAsStringSync();

  Future<AssetGenerateResult> generate([
    AssetsCore? using,
    Map<String, Object?> arguments = const {},
  ]) async =>
      (await (using ?? core()).invoke('generate', arguments: arguments))!
          as AssetGenerateResult;

  const flutterPubspec = '''
name: app
environment:
  sdk: ^3.9.0
dependencies:
  flutter:
    sdk: flutter

flutter:
  uses-material-design: true
  assets:
    - shorebird.yaml
  fonts:
    - family: DMSans
      fonts:
        - asset: assets/fonts/DMSans-Regular.ttf
    - family: Source Serif 4
      fonts:
        - asset: assets/fonts/SourceSerif4.ttf
''';

  setUp(() {
    root = Directory.systemTemp.createTempSync('fw_assets_generate_test');
  });
  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  group('a Flutter package', () {
    setUp(() {
      writeText('pubspec.yaml', flutterPubspec);
      write('assets/logo.png', _png(64, 32));
      writeText('assets/logo.svg', '<svg width="16px" height="16"></svg>');
      write('assets/icons/home.png', _png(24, 24));
      write('assets/icons/2.0x/home.png', _png(48, 48));
      writeText(
        'assets/icons/navbar/back.svg',
        '<?xml version="1.0"?>\n'
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24.5 30"/>',
      );
      write('assets/icons/favicon.ico', _ico());
      writeText('assets/i18n/en.json', '{}');
      writeText('assets/i18n/default.json', '{}');
      writeText('assets/fonts/DMSans-Regular.ttf', 'font');
      writeText('assets/fonts/SourceSerif4.ttf', 'font');
      writeText('assets/fonts/Unused.otf', 'font');
      writeText('assets/fonts/OFL.txt', 'licence');
      writeText('assets/.DS_Store', '');
      writeText('assets/.hidden/secret.txt', '');
    });

    test('writes the folder lines between the markers', () async {
      await generate();
      expect(read('pubspec.yaml'), '''
name: app
environment:
  sdk: ^3.9.0
dependencies:
  flutter:
    sdk: flutter

flutter:
  uses-material-design: true
  assets:
    - shorebird.yaml
    $assetsBeginMarker
    - assets/
    - assets/fonts/OFL.txt
    - assets/i18n/
    - assets/icons/
    - assets/icons/navbar/
    $assetsEndMarker
  fonts:
    - family: DMSans
      fonts:
        - asset: assets/fonts/DMSans-Regular.ttf
    - family: Source Serif 4
      fonts:
        - asset: assets/fonts/SourceSerif4.ttf
''');
    });

    test('writes a getter per folder and per file', () async {
      var result = await generate();
      var code = read('lib/src/assets.g.dart');

      expect(
        code,
        contains("import 'package:flutter/widgets.dart' show AssetImage;"),
      );
      expect(code, contains('const assets = _Assets();'));
      expect(code, contains('_AssetsIcons get icons => const _AssetsIcons();'));
      expect(
        code,
        contains(
          '_AssetsIconsNavbar get navbar => const _AssetsIconsNavbar();',
        ),
      );
      // Two files that differ only by extension.
      expect(
        code,
        contains(
          'ImageAsset get logoPng =>\n'
          "      const ImageAsset('assets/logo.png', width: 64, height: 32);",
        ),
      );
      expect(
        code,
        contains(
          'VectorAsset get logoSvg =>\n'
          "      const VectorAsset('assets/logo.svg', width: 16, height: 16);",
        ),
      );
      // A density variant is the same getter.
      expect(
        code,
        contains(
          "const ImageAsset('assets/icons/home.png', width: 24, height: 24)",
        ),
      );
      expect(code, isNot(contains('2.0x')));
      // An SVG with only a viewBox.
      expect(code, contains('width: 24.5,'));
      // An image with no size to read is its path.
      expect(
        code,
        contains("String get favicon => 'assets/icons/favicon.ico';"),
      );
      expect(
        code,
        contains(r"String get $default => 'assets/i18n/default.json';"),
      );
      // Hidden files are not assets.
      expect(code, isNot(contains('DS_Store')));
      expect(code, isNot(contains('secret')));

      expect(result.packages.single.images, 2);
      expect(result.packages.single.vectors, 2);
    });

    test('keeps a getter for a font file that ships, and none for one that '
        'does not', () async {
      var result = await generate();
      var code = read('lib/src/assets.g.dart');

      expect(
        code,
        contains(
          "String get dmSansRegular => 'assets/fonts/DMSans-Regular.ttf';",
        ),
      );
      expect(code, isNot(contains('Unused')));
      expect(result.packages.single.unshippedFonts, [
        'assets/fonts/Unused.otf',
      ]);
    });

    test('names the font families as constants', () async {
      await generate();
      var code = read('lib/src/assets.g.dart');
      expect(code, contains('abstract final class FontFamilies {'));
      expect(code, contains("static const dmSans = 'DMSans';"));
      expect(code, contains("static const sourceSerif4 = 'Source Serif 4';"));
    });

    test('writes Dart that parses', () async {
      await generate();
      var parsed = parseString(content: read('lib/src/assets.g.dart'));
      expect(parsed.errors, isEmpty);
    });

    test('changes nothing the second time', () async {
      var first = await generate();
      expect(first.packages.single.changed, [
        'pubspec.yaml',
        p.join('lib', 'src', 'assets.g.dart'),
      ]);
      var pubspec = read('pubspec.yaml');
      var code = read('lib/src/assets.g.dart');

      var second = await generate();
      expect(second.packages.single.changed, isEmpty);
      expect(read('pubspec.yaml'), pubspec);
      expect(read('lib/src/assets.g.dart'), code);
    });

    test(
      'check writes nothing and fails when a file is not up to date',
      () async {
        var stale = await generate(null, {'check': true});
        expect(stale.ok, isFalse);
        expect(stale.packages.single.changed, hasLength(2));
        expect(read('pubspec.yaml'), flutterPubspec);
        expect(
          File(p.join(root.path, 'lib/src/assets.g.dart')).existsSync(),
          isFalse,
        );

        await generate();
        var fresh = await generate(null, {'check': true});
        expect(fresh.ok, isTrue);

        write('assets/onboarding/step1.png', _png(2, 2));
        var added = await generate(null, {'check': 'true'});
        expect(added.ok, isFalse);
      },
    );

    test('reads the size of an SVG that is not UTF-8', () async {
      // `flutter_svg` draws this one: the byte it cannot decode is in a
      // comment.
      write(
        'assets/latin.svg',
        latin1.encode(
          '<?xml version="1.0" encoding="iso-8859-1"?>\n'
          '<!-- caf\u00e9 -->\n'
          '<svg width="12" height="8"></svg>',
        ),
      );
      await generate();
      expect(
        read('lib/src/assets.g.dart'),
        contains(
          'VectorAsset get latin =>\n'
          "      const VectorAsset('assets/latin.svg', width: 12, height: 8);",
        ),
      );
    });

    test('returns the path of an SVG written in UTF-16', () async {
      const svg = '<svg width="12" height="8"></svg>';
      write('assets/wide.svg', [
        0xFF,
        0xFE,
        for (var unit in svg.codeUnits) ...[unit & 0xFF, unit >> 8],
      ]);
      await generate();
      expect(
        read('lib/src/assets.g.dart'),
        contains("String get wide => 'assets/wide.svg';"),
      );
    });

    test('leaves a folder declared by hand to its own line', () async {
      writeText(
        'pubspec.yaml',
        flutterPubspec.replaceFirst(
          '    - shorebird.yaml\n',
          '    - shorebird.yaml\n'
              '    - path: assets/i18n/\n'
              '      transformers:\n'
              '        - package: some_transformer\n',
        ),
      );
      var result = await generate();
      expect(
        result.packages.single.pubspecLines,
        isNot(contains('assets/i18n/')),
      );
      expect(read('lib/src/assets.g.dart'), contains('String get en =>'));
    });
  });

  test('a plain Dart package gets int sizes and no pubspec lines', () async {
    const pubspec = '''
name: server
environment:
  sdk: ^3.9.0
dependencies:
  shelf: ^1.4.0
''';
    writeText('pubspec.yaml', pubspec);
    write('assets/mark.png', _png(10, 20));
    writeText('assets/templates/welcome.html', '<p>hi</p>');

    var result = await generate();
    var code = read('lib/src/assets.g.dart');

    expect(read('pubspec.yaml'), pubspec);
    expect(result.packages.single.flutter, isFalse);
    expect(result.packages.single.pubspecLines, isEmpty);
    expect(code, isNot(contains('package:flutter')));
    expect(code, contains('final class ImageAsset {'));
    expect(code, contains('final int width;'));
    expect(
      code,
      contains(
        "ImageAsset get mark =>\n      const ImageAsset('assets/mark.png', width: 10, height: 20);",
      ),
    );
    expect(
      code,
      contains("String get welcome => 'assets/templates/welcome.html';"),
    );
    expect(parseString(content: code).errors, isEmpty);
  });

  test('formats for the language version the package is on', () async {
    writeText('pubspec.yaml', flutterPubspec.replaceFirst('^3.9.0', '^3.5.0'));
    write('assets/mark.png', _png(2, 2));
    await generate();
    // Before 3.7, `dart format` adds no trailing comma when it splits a list.
    expect(
      read('lib/src/assets.g.dart'),
      contains(
        '  const ImageAsset(super.assetName,\n'
        '      {required this.width, required this.height});',
      ),
    );
  });

  group('refuses', () {
    test('a package with no output', () async {
      writeText('pubspec.yaml', flutterPubspec);
      var plain = core(
        packages: [
          {'path': '.'},
        ],
      );
      await expectLater(generate(plain), throwsA(isA<ActionRefusal>()));
      await expectLater(
        generate(plain, {'package': '.'}),
        throwsA(isA<ActionRefusal>()),
      );
    });

    test('a package older than Dart 3', () async {
      writeText(
        'pubspec.yaml',
        flutterPubspec.replaceFirst('^3.9.0', '">=2.19.0 <3.0.0"'),
      );
      writeText('assets/notes.txt', '');
      await expectLater(generate(), throwsA(isA<ActionRefusal>()));
    });

    test('a directory that is not there', () async {
      writeText('pubspec.yaml', flutterPubspec);
      await expectLater(generate(), throwsA(isA<ActionRefusal>()));
    });

    test('and writes nothing when one package of several fails', () async {
      writeText('pubspec.yaml', flutterPubspec);
      writeText('assets/notes.txt', '');
      Directory(p.join(root.path, 'other')).createSync();
      writeText('other/pubspec.yaml', 'name: other\n');
      var both = core(
        packages: [
          {'path': '.', 'output': 'lib/src/assets.g.dart'},
          {'path': 'other', 'output': 'lib/assets.g.dart'},
        ],
      );
      await expectLater(generate(both), throwsA(isA<ActionRefusal>()));
      expect(read('pubspec.yaml'), flutterPubspec);
    });
  });
}

List<int> _png(int width, int height) =>
    img.encodePng(img.Image(width: width, height: height));

/// An `.ico` whose directory entry reads as 0 × 0, which is how the format
/// writes 256 pixels.
List<int> _ico() => img.encodeIco(img.Image(width: 256, height: 256));
