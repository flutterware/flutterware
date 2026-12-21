import 'package:flutter_test/flutter_test.dart';
import 'package:flutterware_app/src/assets/generate/asset_tree_source.dart';
import 'package:flutterware_app/src/assets/generate/pubspec_assets.dart';
import 'package:flutterware_app/src/session/job.dart';

void main() {
  group('assetLines', () {
    test('one line per folder that holds files, at any depth', () {
      var root = _tree([
        'assets/logo.png',
        'assets/icons/home.png',
        'assets/icons/navbar/back.svg',
        'assets/i18n/en.json',
      ]);
      expect(assetLines(root), [
        'assets/',
        'assets/i18n/',
        'assets/icons/',
        'assets/icons/navbar/',
      ]);
    });

    test('a folder of subfolders and nothing else gets no line', () {
      expect(assetLines(_tree(['assets/icons/home.png'])), ['assets/icons/']);
    });

    test('a folder holding fonts lists its other files one by one', () {
      var root = _tree([
        'assets/fonts/DMSans-Regular.ttf',
        'assets/fonts/DMSans-Bold.TTF',
        'assets/fonts/OFL.txt',
        'assets/fonts/icons.woff2',
        'assets/fonts/legacy/Old.otf',
      ]);
      expect(assetLines(root), ['assets/fonts/OFL.txt']);
    });

    test('an entry already declared by hand is not written again', () {
      var root = _tree(['assets/svg/a.svg', 'assets/png/a.png']);
      expect(assetLines(root, declaredByHand: {'assets/svg/'}), [
        'assets/png/',
      ]);
    });
  });

  group('withLines', () {
    test('adds the block after the last entry and keeps every other byte', () {
      const source = '''
name: app
dependencies:
  flutter:
    sdk: flutter

flutter:
  uses-material-design: true
  assets:
    - shorebird.yaml
    - path: assets/paid/
      flavors:
        - paid
    # A comment about what follows.
  fonts:
    - family: DMSans
      fonts:
        - asset: fonts/DMSans-Regular.ttf
''';
      var result = PubspecAssets.parse(source)
          .withLines(['assets/', 'assets/icons/']);
      expect(result, '''
name: app
dependencies:
  flutter:
    sdk: flutter

flutter:
  uses-material-design: true
  assets:
    - shorebird.yaml
    - path: assets/paid/
      flavors:
        - paid
    $assetsBeginMarker
    - assets/
    - assets/icons/
    $assetsEndMarker
    # A comment about what follows.
  fonts:
    - family: DMSans
      fonts:
        - asset: fonts/DMSans-Regular.ttf
''');
    });

    test('adds assets: under flutter: when it is missing', () {
      const source = '''
name: app
flutter:
  uses-material-design: true
''';
      expect(PubspecAssets.parse(source).withLines(['assets/']), '''
name: app
flutter:
  assets:
    $assetsBeginMarker
    - assets/
    $assetsEndMarker
  uses-material-design: true
''');
    });

    test('fills an assets: that is empty', () {
      const source = '''
flutter:
  assets:
  fonts: []
''';
      expect(PubspecAssets.parse(source).withLines(['assets/']), '''
flutter:
  assets:
    $assetsBeginMarker
    - assets/
    $assetsEndMarker
  fonts: []
''');
    });

    test('fills a flutter: that is empty', () {
      const source = '''
name: app
flutter:

dev_dependencies: {}
''';
      expect(PubspecAssets.parse(source).withLines(['assets/']), '''
name: app
flutter:
  assets:
    $assetsBeginMarker
    - assets/
    $assetsEndMarker

dev_dependencies: {}
''');
    });

    test('adds flutter: at the end when there is none', () {
      expect(PubspecAssets.parse('name: app').withLines(['assets/']), '''
name: app

flutter:
  assets:
    $assetsBeginMarker
    - assets/
    $assetsEndMarker
''');
    });

    test('rewrites only what is between the markers', () {
      const source =
          '''
flutter:
  assets:
    - shorebird.yaml
    $assetsBeginMarker
    - assets/
    - assets/old/
    $assetsEndMarker
    - path: assets/svg/
      transformers:
        - package: vector_graphics_compiler
''';
      expect(
        PubspecAssets.parse(source).withLines(['assets/', 'assets/new/']),
        '''
flutter:
  assets:
    - shorebird.yaml
    $assetsBeginMarker
    - assets/
    - assets/new/
    $assetsEndMarker
    - path: assets/svg/
      transformers:
        - package: vector_graphics_compiler
''',
      );
    });

    test('is the same pubspec when run on its own output', () {
      const source = '''
flutter:
  assets:
    - shorebird.yaml
''';
      var once = PubspecAssets.parse(source).withLines(['assets/']);
      expect(PubspecAssets.parse(once).withLines(['assets/']), once);
    });

    test('leaves a pubspec with no markers and no lines alone', () {
      const source = 'name: app\nflutter:\n  uses-material-design: true\n';
      expect(PubspecAssets.parse(source).withLines([]), source);
    });

    test('empties the block when there is nothing left to write', () {
      const source =
          '''
flutter:
  assets:
    $assetsBeginMarker
    - assets/
    $assetsEndMarker
''';
      expect(PubspecAssets.parse(source).withLines([]), '''
flutter:
  assets:
    $assetsBeginMarker
    $assetsEndMarker
''');
    });

    test('keeps Windows line endings', () {
      var source = 'flutter:\r\n  assets:\r\n    - a.txt\r\n';
      expect(
        PubspecAssets.parse(source).withLines(['assets/']),
        'flutter:\r\n  assets:\r\n    - a.txt\r\n'
        '    $assetsBeginMarker\r\n    - assets/\r\n    $assetsEndMarker\r\n',
      );
    });

    test('quotes a path YAML would read differently', () {
      var result = PubspecAssets.parse('flutter:\n  assets:\n    - a.txt\n')
          .withLines(['assets/my folder/', "assets/it's/"]);
      expect(result, contains("    - 'assets/my folder/'\n"));
      expect(result, contains("    - 'assets/it''s/'\n"));
    });

    test('refuses one marker without the other', () {
      expect(
        () => PubspecAssets.parse('''
flutter:
  assets:
    $assetsBeginMarker
    - assets/
'''),
        throwsA(isA<ActionRefusal>()),
      );
    });

    test('refuses markers that are not under assets:', () {
      const source =
          '''
flutter:
  assets:
    - a.txt
  fonts:
    $assetsBeginMarker
    $assetsEndMarker
    - family: A
      fonts:
        - asset: a.ttf
''';
      expect(
        () => PubspecAssets.parse(source).withLines(['assets/']),
        throwsA(isA<ActionRefusal>()),
      );
    });

    test('refuses an assets: written on one line', () {
      expect(
        () =>
            PubspecAssets.parse('flutter:\n  assets: [a.txt]\n')
                .withLines(['assets/']),
        throwsA(isA<ActionRefusal>()),
      );
    });
  });

  group('reading', () {
    test('entries outside the markers are declared by hand', () {
      var pubspec = PubspecAssets.parse('''
flutter:
  assets:
    - shorebird.yaml
    $assetsBeginMarker
    - assets/
    $assetsEndMarker
    - path: assets/svg/
      transformers:
        - package: vector_graphics_compiler
''');
      expect(pubspec.declaredByHand, {'shorebird.yaml', 'assets/svg/'});
    });

    test('font families, with the files each names', () {
      var pubspec = PubspecAssets.parse('''
flutter:
  fonts:
    - family: DMSans
      fonts:
        - asset: assets/fonts/DMSans-Regular.ttf
        - asset: assets/fonts/DMSans-Bold.ttf
          weight: 700
    - family: Icons
      fonts:
        - asset: assets/fonts/icons.ttf
''');
      expect(pubspec.fontFamilies.map((f) => f.family), ['DMSans', 'Icons']);
      expect(pubspec.fontFamilies.first.files, [
        'assets/fonts/DMSans-Regular.ttf',
        'assets/fonts/DMSans-Bold.ttf',
      ]);
    });

    test('a package that depends on the Flutter SDK is a Flutter package', () {
      expect(
        PubspecAssets.parse('''
dependencies:
  flutter:
    sdk: flutter
''').isFlutter,
        isTrue,
      );
      expect(
        PubspecAssets.parse('dependencies:\n  shelf: ^1.0.0\n').isFlutter,
        isFalse,
      );
    });
  });
}

AssetSourceFolder _tree(List<String> keys) {
  var root = AssetSourceFolder('assets');
  for (var key in keys) {
    var segments = key.split('/').skip(1).toList();
    var folder = root;
    for (var name in segments.take(segments.length - 1)) {
      folder = folder.folders.putIfAbsent(
        name,
        () => AssetSourceFolder('${folder.key}/$name'),
      );
    }
    folder.files.add(AssetSourceFile(key: key, path: '/nowhere/$key'));
  }
  return root;
}
