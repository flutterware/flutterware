/// The `flutter: assets:` lines `fw run assets generate` keeps in a pubspec.
///
/// Flutter has no recursive asset folders: `- assets/` ships the files
/// directly in `assets/` and nothing below it, and `- assets/**` fails the
/// build. So a folder tree needs one line per folder that holds files, and
/// the generator writes them, between two marker comments, leaving every
/// other byte of the pubspec as it was.
library;

import 'dart:math' as math;

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../../session/job.dart';
import 'asset_tree_source.dart';

/// The comment that opens the generated lines.
const assetsBeginMarker = '# Begin: written by `fw run assets generate`';

/// The comment that closes them.
const assetsEndMarker = '# End: written by `fw run assets generate`';

/// Extensions of the files `fonts:` ships. A folder holding one gets no
/// folder line, because a folder line would ship every font in it a second
/// time, declared in no family or not.
const fontExtensions = {'.ttf', '.otf', '.ttc', '.woff', '.woff2'};

bool isFontFile(String path) =>
    fontExtensions.contains(p.extension(path).toLowerCase());

/// The entries [root] needs under `flutter: assets:`, sorted.
///
/// One `folder/` line per folder that holds files. A folder holding a font
/// file lists its other files one by one instead. [declaredByHand] are left
/// out: a folder declared outside the markers, with `transformers:` say, is
/// already in the bundle, and declaring it twice is at best noise.
List<String> assetLines(
  AssetSourceFolder root, {
  Set<String> declaredByHand = const {},
}) {
  var lines = <String>[];
  void visit(AssetSourceFolder folder) {
    if (folder.files.isNotEmpty) {
      if (folder.files.any((file) => isFontFile(file.key))) {
        for (var file in folder.files) {
          if (!isFontFile(file.key)) lines.add(file.key);
        }
      } else {
        lines.add('${folder.key}/');
      }
    }
    folder.folders.values.forEach(visit);
  }

  visit(root);
  lines.removeWhere(declaredByHand.contains);
  lines.sort();
  return lines;
}

/// A pubspec, read for what the generator needs from it and rewritten with
/// new lines between the markers.
class PubspecAssets {
  PubspecAssets._(this.source, this._root, this._markers);

  /// Reads [source]. Throws an [ActionRefusal] for a pubspec the generator
  /// cannot write into safely: one that does not parse, or one whose markers
  /// are broken.
  factory PubspecAssets.parse(String source, {String name = 'pubspec.yaml'}) {
    YamlNode root;
    try {
      root = loadYamlNode(source);
    } on YamlException catch (e) {
      throw ActionRefusal('$name does not parse: ${e.message}');
    }
    return PubspecAssets._(source, root, _findMarkers(source, name));
  }

  final String source;
  final YamlNode _root;
  final _Markers? _markers;

  YamlMap? get _flutter => switch (_root) {
    YamlMap(:var nodes) when nodes['flutter'] is YamlMap =>
      nodes['flutter']! as YamlMap,
    _ => null,
  };

  /// True for a package that depends on the Flutter SDK. Anything else, a
  /// server say, has no asset bundle and gets no pubspec lines.
  bool get isFlutter => switch (_root) {
    YamlMap(:var nodes) => switch (nodes['dependencies']) {
      YamlMap dependencies => switch (dependencies.nodes['flutter']) {
        YamlMap flutter => flutter['sdk'] == 'flutter',
        _ => false,
      },
      _ => false,
    },
    _ => false,
  };

  /// The language version the package is written in: the lower bound of its
  /// SDK constraint, or null when it does not say.
  String? get sdkConstraint => switch (_root) {
    YamlMap(:var nodes) => switch (nodes['environment']) {
      YamlMap environment => switch (environment['sdk']) {
        String sdk => sdk,
        _ => null,
      },
      _ => null,
    },
    _ => null,
  };

  /// The `fonts:` families, in the order the pubspec declares them.
  List<({String family, List<String> files})> get fontFamilies => [
    for (var family in switch (_flutter?['fonts']) {
      YamlList list => list,
      _ => const [],
    })
      if (family case {'family': String name})
        (
          family: name,
          files: [
            for (var font in switch (family['fonts']) {
              YamlList list => list,
              _ => const [],
            })
              if (font case {'asset': String asset}) asset,
          ],
        ),
  ];

  /// Every `assets:` entry outside the markers, as the path it names.
  Set<String> get declaredByHand {
    var assets = _flutter?.nodes['assets'];
    if (assets is! YamlList) return const {};
    return {
      for (var item in assets.nodes)
        if (!_isGenerated(item)) ?_pathOf(item),
    };
  }

  bool _isGenerated(YamlNode item) {
    var markers = _markers;
    if (markers == null) return false;
    var offset = item.span.start.offset;
    return offset > markers.begin && offset < markers.end;
  }

  static String? _pathOf(YamlNode item) => switch (item) {
    YamlScalar(:String value) => value,
    YamlMap() => switch (item['path']) {
      String path => path,
      _ => null,
    },
    _ => null,
  };

  /// The pubspec with [lines] between the markers, adding the markers, and
  /// `assets:` or `flutter:` where they are missing.
  ///
  /// Nothing outside the markers changes. A pubspec without markers and with
  /// no lines to write is returned as it is.
  String withLines(List<String> lines) {
    var newline = source.contains('\r\n') ? '\r\n' : '\n';
    String block(String indent) => [
      '$indent$assetsBeginMarker',
      for (var line in lines) '$indent- ${yamlScalar(line)}',
      '$indent$assetsEndMarker',
    ].map((line) => '$line$newline').join();

    String result;
    if (_markers case var markers?) {
      var indent = markers.indent;
      var inner = [
        for (var line in lines) '$indent- ${yamlScalar(line)}$newline',
      ].join();
      result =
          source.substring(0, markers.afterBegin) +
          inner +
          source.substring(markers.beforeEnd);
    } else if (lines.isEmpty) {
      return source;
    } else {
      result = _insert(block, newline);
    }

    _verify(result, lines);
    return result;
  }

  String _insert(String Function(String indent) block, String newline) {
    var root = _root;
    if (root is! YamlMap) {
      throw ActionRefusal('pubspec.yaml is not a map of keys.');
    }

    var flutterKey = _keyNode(root, 'flutter');
    var flutter = root.nodes['flutter'];
    if (flutterKey == null) {
      var head = source.isEmpty || source.endsWith('\n')
          ? source
          : '$source$newline';
      return '$head${newline}flutter:$newline  assets:$newline${block('    ')}';
    }
    if (flutter is YamlScalar && flutter.value == null) {
      var keyColumn = flutterKey.span.start.column;
      var childIndent = ' ' * (keyColumn + 2);
      return _insertAfterLine(
        flutterKey.span.start.offset,
        '${childIndent}assets:$newline${block('$childIndent  ')}',
      );
    }
    if (flutter is! YamlMap || flutter.style != CollectionStyle.BLOCK) {
      throw ActionRefusal(
        'In pubspec.yaml, flutter: is not written as a block of keys, one per '
        'line. Write it that way, then run this again.',
      );
    }

    var assetsKey = _keyNode(flutter, 'assets');
    var assets = flutter.nodes['assets'];
    if (assetsKey == null) {
      var childIndent = ' ' * _childColumn(flutter, flutterKey);
      return _insertAfterLine(
        flutterKey.span.start.offset,
        '${childIndent}assets:$newline${block('$childIndent  ')}',
      );
    }
    if (assets is YamlScalar && assets.value == null) {
      var itemIndent = ' ' * (assetsKey.span.start.column + 2);
      return _insertAfterLine(assetsKey.span.start.offset, block(itemIndent));
    }
    if (assets is! YamlList ||
        assets.style != CollectionStyle.BLOCK ||
        assets.nodes.isEmpty) {
      throw ActionRefusal(
        'In pubspec.yaml, flutter: assets: is not a list with one entry per '
        'line. Write it that way, then run this again.',
      );
    }

    var itemIndent = _dashIndent(assets.nodes.first);
    return _insertAfterLine(_contentEnd(assets.nodes.last), block(itemIndent));
  }

  /// Where the text of [node] ends. A block collection's own span runs on to
  /// the next token, past any comment lines below it, so this follows its
  /// last entry down to a scalar.
  static int _contentEnd(YamlNode node) => switch (node) {
    YamlList(style: CollectionStyle.BLOCK, :var nodes) when nodes.isNotEmpty =>
      _contentEnd(nodes.last),
    YamlMap(style: CollectionStyle.BLOCK, :var nodes) when nodes.isNotEmpty =>
      math.max(
        _contentEnd(nodes.keys.last as YamlNode),
        _contentEnd(nodes.values.last),
      ),
    _ => node.span.end.offset,
  };

  /// [text] inserted at the start of the line after the one holding [offset].
  String _insertAfterLine(int offset, String text) {
    var lineEnd = source.indexOf('\n', offset);
    if (lineEnd == -1) {
      var newline = text.endsWith('\r\n') ? '\r\n' : '\n';
      return '$source$newline$text';
    }
    return source.substring(0, lineEnd + 1) +
        text +
        source.substring(lineEnd + 1);
  }

  /// Where [map]'s keys start, or two spaces in from its own key.
  int _childColumn(YamlMap map, YamlNode key) {
    for (var child in map.nodes.keys) {
      if (child is YamlNode) return child.span.start.column;
    }
    return key.span.start.column + 2;
  }

  /// The indentation in front of the `-` that opens [item].
  String _dashIndent(YamlNode item) {
    var start = item.span.start;
    var lineStart = start.offset - start.column;
    var head = source.substring(lineStart, start.offset);
    var match = RegExp(r'^([ \t]*)-\s').firstMatch(head);
    if (match == null) {
      throw ActionRefusal(
        'In pubspec.yaml, an entry under flutter: assets: does not start '
        'with "- " on its own line. Write it that way, then run this again.',
      );
    }
    return match[1]!;
  }

  static YamlNode? _keyNode(YamlMap map, String key) {
    for (var node in map.nodes.keys) {
      if (node is YamlScalar && node.value == key) return node;
    }
    return null;
  }

  /// Fails before anything is written if [result] does not hold [lines] under
  /// `flutter: assets:`, which is where markers moved by hand would put them.
  void _verify(String result, List<String> lines) {
    Object? parsed;
    try {
      parsed = loadYaml(result);
    } on YamlException catch (e) {
      throw ActionRefusal(
        'Writing the asset lines would leave pubspec.yaml unreadable '
        '(${e.message}). Check that the two "fw run assets generate" comments '
        'sit under flutter: assets:, at the indentation of its entries.',
      );
    }
    var assets = switch (parsed) {
      {'flutter': {'assets': List assets}} => assets,
      _ => const [],
    };
    var written = {for (var entry in assets) entry};
    if (!lines.every(written.contains)) {
      throw ActionRefusal(
        'The two "fw run assets generate" comments in pubspec.yaml are not '
        'under flutter: assets:. Move them there, at the indentation of its '
        'entries, or delete both, then run this again.',
      );
    }
  }
}

class _Markers {
  _Markers({
    required this.begin,
    required this.afterBegin,
    required this.beforeEnd,
    required this.end,
    required this.indent,
  });

  /// Offset of the begin marker's line.
  final int begin;

  /// Offset of the line after the begin marker.
  final int afterBegin;

  /// Offset of the end marker's line.
  final int beforeEnd;

  /// Offset of the end of the end marker's line.
  final int end;

  /// What sits in front of the begin marker, and so in front of every line.
  final String indent;
}

_Markers? _findMarkers(String source, String name) {
  var begins = <RegExpMatch>[];
  var ends = <RegExpMatch>[];
  for (var match in RegExp(
    r'^([ \t]*)(#[^\r\n]*)\r?$',
    multiLine: true,
  ).allMatches(source)) {
    var comment = match[2]!;
    if (comment.startsWith(assetsBeginMarker)) begins.add(match);
    if (comment.startsWith(assetsEndMarker)) ends.add(match);
  }
  if (begins.isEmpty && ends.isEmpty) return null;
  if (begins.length != 1 ||
      ends.length != 1 ||
      ends.single.start < begins.single.start) {
    throw ActionRefusal(
      '$name should have one "$assetsBeginMarker" line followed by one '
      '"$assetsEndMarker" line, and has ${begins.length} and '
      '${ends.length}${begins.length == 1 && ends.length == 1 ? ', in the wrong order' : ''}. '
      'Fix them, or delete both, then run this again.',
    );
  }
  var begin = begins.single;
  var end = ends.single;
  var afterBegin = source.indexOf('\n', begin.end);
  return _Markers(
    begin: begin.start,
    afterBegin: afterBegin == -1 ? source.length : afterBegin + 1,
    beforeEnd: end.start,
    end: end.end,
    indent: begin[1]!,
  );
}

/// [value] as a YAML scalar: plain when that reads back as the same string,
/// single-quoted otherwise.
String yamlScalar(String value) {
  if (_plain.hasMatch(value)) return value;
  return "'${value.replaceAll("'", "''")}'";
}

final _plain = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_./+=-]*$');
