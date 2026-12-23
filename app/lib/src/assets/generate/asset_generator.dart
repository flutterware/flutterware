/// `fw run assets generate` for one package: the folder in, a Dart file and
/// the pubspec's asset lines out.
///
/// Split in two so `check` can ask what would change without writing it:
/// [planAssetGeneration] reads and computes, [AssetGenerationPlan.apply]
/// writes the files whose content differs and nothing else. Running it twice
/// writes nothing the second time, which is what lets CI run it and fail on
/// a diff.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:yaml/yaml.dart';

import '../../session/job.dart';
import 'asset_code.dart';
import 'asset_tree_source.dart';
import 'pubspec_assets.dart';

/// The folder a package's getters are read from when it names none.
const defaultAssetDirectory = 'assets';

/// One file's content, before and after.
class PlannedFile {
  PlannedFile({required this.path, required this.before, required this.after});

  /// Absolute.
  final String path;

  /// Null when the file does not exist yet.
  final String? before;
  final String after;

  bool get changes => before != after;
}

/// What generating one package will do.
class AssetGenerationPlan {
  AssetGenerationPlan({
    required this.flutter,
    required this.dart,
    required this.pubspec,
    required this.lines,
    required this.values,
    required this.fontFamilies,
    required this.unshippedFonts,
  });

  /// A Flutter package. Anything else gets no pubspec lines.
  final bool flutter;

  final PlannedFile dart;

  /// Null for a package that is not a Flutter package.
  final PlannedFile? pubspec;

  /// The lines between the markers.
  final List<String> lines;

  /// Every getter's file, and what it returns.
  final Map<String, AssetValue> values;

  final List<String> fontFamilies;

  /// Font files no `fonts:` entry names. They are not in the bundle, so they
  /// get no getter.
  final List<String> unshippedFonts;

  /// The files that would change, absolute.
  List<String> get changes => [
    for (var file in [?pubspec, dart])
      if (file.changes) file.path,
  ];

  /// Writes the files that change.
  void apply() {
    for (var file in [?pubspec, dart]) {
      if (!file.changes) continue;
      File(file.path)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(file.after);
    }
  }
}

/// Reads [directory] in the package at [packageRoot] and works out the Dart
/// file at [output] and, for a Flutter package, the pubspec's asset lines.
///
/// Throws an [ActionRefusal] when it cannot do either safely.
AssetGenerationPlan planAssetGeneration({
  required String packageRoot,
  required String directory,
  required String output,
}) {
  var outputPath = p.normalize(p.join(packageRoot, output));
  var directoryPath = p.normalize(p.join(packageRoot, directory));
  if (p.isWithin(directoryPath, outputPath)) {
    throw ActionRefusal(
      'The output $output is inside $directory, so it would get a getter of '
      'its own. Write it somewhere else, under lib/ for instance.',
    );
  }

  var pubspecPath = p.join(packageRoot, 'pubspec.yaml');
  var pubspecFile = File(pubspecPath);
  if (!pubspecFile.existsSync()) {
    throw ActionRefusal('There is no pubspec.yaml in $packageRoot.');
  }
  var pubspecSource = pubspecFile.readAsStringSync();
  var pubspec = PubspecAssets.parse(pubspecSource);
  var flutter = pubspec.isFlutter;

  var root = readAssetSource(packageRoot, directory);
  var byHand = flutter ? pubspec.declaredByHand : const <String>{};
  var families = flutter
      ? pubspec.fontFamilies
      : const <({String family, List<String> files})>[];
  var shippedFonts = {for (var family in families) ...family.files};
  var (:values, :unshipped) = assetValues(
    root,
    flutter: flutter,
    shippedFonts: {
      ...shippedFonts,
      ...byHand,
      // A font file under a folder declared by hand ships with the folder.
      for (var file in _files(root))
        if (byHand.contains('${p.posix.dirname(file)}/')) file,
    },
  );
  var lines = flutter
      ? assetLines(root, declaredByHand: byHand)
      : const <String>[];

  var languageVersion = languageVersionOf(pubspec.sdkConstraint);
  if (languageVersion != null && languageVersion.major < 3) {
    throw ActionRefusal(
      'The getters need Dart 3, and pubspec.yaml says sdk: '
      '"${pubspec.sdkConstraint}". Raise it to ^3.0.0 or later.',
    );
  }
  var code = writeAssetCode(
    AssetCodeInput(
      root: root,
      flutter: flutter,
      values: values,
      fontFamilies: [for (var family in families) family.family],
      languageVersion: languageVersion,
      pageWidth: pageWidthFor(p.dirname(outputPath)),
    ),
  );

  var dartFile = File(outputPath);
  return AssetGenerationPlan(
    flutter: flutter,
    dart: PlannedFile(
      path: outputPath,
      before: dartFile.existsSync() ? dartFile.readAsStringSync() : null,
      after: code,
    ),
    pubspec: flutter
        ? PlannedFile(
            path: pubspecPath,
            before: pubspecSource,
            after: pubspec.withLines(lines),
          )
        : null,
    lines: lines,
    values: values,
    fontFamilies: [for (var family in families) family.family],
    unshippedFonts: unshipped,
  );
}

Iterable<String> _files(AssetSourceFolder folder) sync* {
  for (var file in folder.files) {
    yield file.key;
  }
  for (var child in folder.folders.values) {
    yield* _files(child);
  }
}

/// The language version an SDK constraint such as `^3.7.0` puts a package
/// on, which decides how `dart format` lays out its code.
Version? languageVersionOf(String? constraint) {
  if (constraint == null) return null;
  try {
    if (VersionConstraint.parse(constraint) case VersionRange(:var min?)) {
      return Version(min.major, min.minor, 0);
    }
  } on FormatException {
    return null;
  }
  return null;
}

/// The `formatter: page_width:` in the nearest `analysis_options.yaml` at or
/// above [directory], as `dart format` reads it. Files it includes are not
/// followed.
int? pageWidthFor(String directory) {
  var current = p.normalize(p.absolute(directory));
  while (true) {
    var options = File(p.join(current, 'analysis_options.yaml'));
    if (options.existsSync()) {
      try {
        return switch (loadYaml(options.readAsStringSync())) {
          {'formatter': {'page_width': int width}} => width,
          _ => null,
        };
      } on YamlException {
        return null;
      }
    }
    var parent = p.dirname(current);
    if (parent == current) return null;
    current = parent;
  }
}
