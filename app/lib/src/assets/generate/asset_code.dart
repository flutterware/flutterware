/// The Dart file `fw run assets generate` writes: one getter per file and per
/// folder, so code says `assets.icons.home` where it used to spell a path.
///
/// Getters rather than constants because Dart has no nested static classes:
/// `assets` is a `const` instance, and each folder is a private class with a
/// `const` constructor, so the whole tree costs nothing at run time. Font
/// families are the exception and real constants, because `TextStyle` wants
/// one in a `const` expression.
///
/// What a getter returns says nothing about how the file reaches the app,
/// so the day assets ship some other way, this file changes and the code
/// that reads it does not.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dart_style/dart_style.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:xml/xml_events.dart';

import '../model/asset_facts.dart';
import '../model/asset_scan.dart';
import 'asset_names.dart';
import 'asset_tree_source.dart';
import 'pubspec_assets.dart';

/// What a getter returns for one file.
sealed class AssetValue {
  const AssetValue();
}

/// A raster, with its size in pixels.
class ImageValue extends AssetValue {
  const ImageValue(this.width, this.height);
  final int width;
  final int height;
}

/// An SVG, with the size it declares.
class VectorValue extends AssetValue {
  const VectorValue(this.width, this.height);
  final double width;
  final double height;
}

/// Anything else, and any image whose size could not be read: the path.
class PathValue extends AssetValue {
  const PathValue();
}

/// Reads what [file] needs to say about itself.
AssetValue valueOf(AssetSourceFile file) {
  var kind = assetKindOf(file.key);
  if (kind == AssetKind.image) {
    var facts = readRaster(File(file.path).readAsBytesSync());
    if (facts != null && facts.width > 0 && facts.height > 0) {
      return ImageValue(facts.width, facts.height);
    }
  } else if (kind == AssetKind.vector) {
    // Decoded as `flutter_svg` does it: a stray Latin-1 byte does not stop the
    // app from drawing the file, so it must not stop this either.
    var source = utf8.decode(
      File(file.path).readAsBytesSync(),
      allowMalformed: true,
    );
    if (readSvgSize(source) case var size?) {
      return VectorValue(size.width, size.height);
    }
  }
  return const PathValue();
}

/// The size an SVG declares, the way `flutter_svg` reads it: `width` and
/// `height` when they are plain numbers or pixels, the `viewBox` otherwise.
({double width, double height})? readSvgSize(String source) {
  try {
    for (var event in parseEvents(source)) {
      if (event is! XmlStartElementEvent) continue;
      if (event.localName != 'svg') return null;
      String? attribute(String name) =>
          event.attributes.where((a) => a.localName == name).firstOrNull?.value;
      var box = attribute('viewBox')
          ?.trim()
          .split(RegExp(r'[\s,]+'))
          .map(double.tryParse)
          .toList();
      double? fromBox(int index) =>
          box != null && box.length == 4 ? box[index] : null;
      var width = _svgLength(attribute('width')) ?? fromBox(2);
      var height = _svgLength(attribute('height')) ?? fromBox(3);
      if (width == null || height == null || width <= 0 || height <= 0) {
        return null;
      }
      return (width: width, height: height);
    }
  } on Exception {
    return null;
  }
  return null;
}

double? _svgLength(String? value) {
  if (value == null) return null;
  var match = RegExp(r'^\s*(\d*\.?\d+(?:[eE][-+]?\d+)?)\s*(?:px)?\s*$')
      .firstMatch(value);
  return match == null ? null : double.parse(match[1]!);
}

/// Everything the file is written from.
class AssetCodeInput {
  AssetCodeInput({
    required this.root,
    required this.flutter,
    required this.values,
    this.fontFamilies = const [],
    this.languageVersion,
    this.pageWidth,
  });

  final AssetSourceFolder root;

  /// A Flutter package: images are `AssetImage`s and sizes are doubles.
  final bool flutter;

  /// What each file's getter returns, by key. A file with no entry gets no
  /// getter.
  final Map<String, AssetValue> values;

  /// Family names, as `fonts:` declares them.
  final List<String> fontFamilies;

  /// The package's language version, which decides how the file is
  /// formatted. The newest when null.
  final Version? languageVersion;

  /// The `formatter: page_width:` the package sets, if any.
  final int? pageWidth;
}

/// The whole file, formatted the way `dart format` formats the package.
String writeAssetCode(AssetCodeInput input) {
  var body = _Writer(input)..writeFolder(input.root, '_Assets');
  var flutter = input.flutter;
  var out = StringBuffer()
    ..writeln(
      '// Written by `fw run assets generate` from the files in '
      '${input.root.key}/.',
    )
    ..writeln(
      '// Do not edit it: add, move or rename files there, then run it again.',
    )
    ..writeln('// ignore_for_file: type=lint')
    ..writeln();
  if (flutter && body.usesImages) {
    out
      ..writeln("import 'package:flutter/widgets.dart' show AssetImage;")
      ..writeln();
  }
  out
    ..writeln('/// The files under `${input.root.key}/`.')
    ..writeln('const assets = _Assets();')
    ..writeln();

  if (input.fontFamilies.isNotEmpty) {
    var names = uniqueNames([
      for (var family in input.fontFamilies) [memberName(family)],
    ]);
    out
      ..writeln('/// The font families pubspec.yaml declares under `fonts:`.')
      ..writeln('abstract final class FontFamilies {');
    for (var (index, family) in input.fontFamilies.indexed) {
      out.writeln('  static const ${names[index]} = ${_literal(family)};');
    }
    out
      ..writeln('}')
      ..writeln();
  }

  out.write(body.classes);

  if (body.usesImages) {
    out.writeln(flutter ? _flutterImageAsset : _dartImageAsset);
  }
  if (body.usesVectors) out.writeln(_vectorAsset);

  var formatter = DartFormatter(
    languageVersion:
        input.languageVersion ?? DartFormatter.latestLanguageVersion,
    pageWidth: input.pageWidth,
  );
  return formatter.format('$out');
}

class _Writer {
  _Writer(this.input);

  final AssetCodeInput input;
  final classes = StringBuffer();
  final _classNames = <String>{};
  var usesImages = false;
  var usesVectors = false;

  void writeFolder(AssetSourceFolder folder, String className) {
    var files = [
      for (var file in folder.files)
        if (input.values[file.key] case var value?) (file: file, value: value),
    ];
    var folders = [
      for (var child in folder.folders.values)
        if (_hasGetters(child)) child,
    ];

    var names = uniqueNames([
      for (var child in folders) [memberName(child.name)],
      for (var (:file, value: _) in files)
        [
          memberName(p.posix.basenameWithoutExtension(file.name)),
          memberName(file.name),
        ],
    ]);
    var folderNames = names.take(folders.length).toList();
    var fileNames = names.skip(folders.length).toList();

    var childClasses = [
      for (var child in folders) _className(className, child.name),
    ];

    classes
      ..writeln('final class $className {')
      ..writeln('  const $className();')
      ..writeln();
    for (var index = 0; index < folders.length; index++) {
      var type = childClasses[index];
      classes.writeln('  $type get ${folderNames[index]} => const $type();');
      if (index == folders.length - 1 && files.isNotEmpty) classes.writeln();
    }
    for (var (index, (:file, :value)) in files.indexed) {
      classes.writeln('  ${_getter(fileNames[index], file.key, value)}');
    }
    classes
      ..writeln('}')
      ..writeln();

    for (var (index, child) in folders.indexed) {
      writeFolder(child, childClasses[index]);
    }
  }

  bool _hasGetters(AssetSourceFolder folder) =>
      folder.files.any((file) => input.values.containsKey(file.key)) ||
      folder.folders.values.any(_hasGetters);

  String _className(String parent, String folder) {
    var base = '$parent${typeNamePart(folder)}';
    if (base == parent) base = '${parent}Folder';
    var name = base;
    for (var n = 2; !_classNames.add(name); n++) {
      name = '$base$n';
    }
    return name;
  }

  String _getter(String name, String key, AssetValue value) {
    var path = _literal(key);
    switch (value) {
      case ImageValue(:var width, :var height):
        usesImages = true;
        return 'ImageAsset get $name => '
            'const ImageAsset($path, width: $width, height: $height);';
      case VectorValue(:var width, :var height):
        usesVectors = true;
        return 'VectorAsset get $name => const VectorAsset($path, '
            'width: ${_number(width)}, height: ${_number(height)});';
      case PathValue():
        return 'String get $name => $path;';
    }
  }
}

String _number(double value) =>
    value == value.roundToDouble() ? '${value.toInt()}' : '$value';

/// [value] as a Dart string literal.
String _literal(String value) {
  var escaped = value
      .replaceAll(r'\', r'\\')
      .replaceAll("'", r"\'")
      .replaceAll(r'$', r'\$');
  return "'$escaped'";
}

const _flutterImageAsset = '''
/// An image file, with its size in pixels as read from the file.
///
/// An `ImageProvider`, so it goes wherever one does: `Image(image: …)`,
/// `DecorationImage(image: …)`.
final class ImageAsset extends AssetImage {
  const ImageAsset(super.assetName, {required this.width, required this.height});

  /// The path the app loads it by.
  String get path => assetName;

  final double width;
  final double height;
}
''';

const _dartImageAsset = '''
/// An image file, with its size in pixels as read from the file.
final class ImageAsset {
  const ImageAsset(this.path, {required this.width, required this.height});

  /// The path, relative to the package.
  final String path;

  final int width;
  final int height;
}
''';

const _vectorAsset = '''
/// An SVG file, with the size it declares.
final class VectorAsset {
  const VectorAsset(this.path, {required this.width, required this.height});

  /// The path the app loads it by.
  final String path;

  final double width;
  final double height;
}
''';

/// The files under [root] that get a getter, and what each returns.
///
/// In a Flutter package a font file gets one only when it ships: when a
/// `fonts:` entry names it or an entry outside the markers declares it. The
/// rest are returned in `unshipped`, since a getter for them would name a
/// file the app does not have.
({Map<String, AssetValue> values, List<String> unshipped}) assetValues(
  AssetSourceFolder root, {
  required bool flutter,
  Set<String> shippedFonts = const {},
}) {
  var values = <String, AssetValue>{};
  var unshipped = <String>[];
  void visit(AssetSourceFolder folder) {
    for (var file in folder.files) {
      if (flutter && isFontFile(file.key) && !shippedFonts.contains(file.key)) {
        unshipped.add(file.key);
        continue;
      }
      values[file.key] = valueOf(file);
    }
    folder.folders.values.forEach(visit);
  }

  visit(root);
  return (values: values, unshipped: unshipped);
}
