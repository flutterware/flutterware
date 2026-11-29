import 'dart:convert';

import 'package:flutterware/plugins.dart';

/// One sample a pages command lists: a page, an email, in one state.
class PageSample {
  const PageSample({
    required this.id,
    required this.path,
    this.name,
    this.group,
    this.viewports,
    this.subject,
    this.text,
  });

  /// `site/home`. Unique in its index.
  final String id;

  /// What answers its HTML, from the server's root: `/site/home`.
  final String path;

  final String? name;
  final String? group;

  /// Its own window sizes, in place of the package's.
  final List<PageViewport>? viewports;

  /// An email's subject, compared exactly.
  final String? subject;

  /// An email's plain-text part, compared exactly.
  final String? text;

  /// What a person calls it: `Site · Home`, or the id.
  String get label => switch ((group, name)) {
    (var group?, var name?) => '$group · $name',
    (_, var name?) => name,
    _ => id,
  };

  Map<String, Object?> toJson() => {
    'id': id,
    'path': path,
    'name': ?name,
    'group': ?group,
    if (viewports case var viewports?)
      'viewports': [for (var viewport in viewports) viewport.toJson()],
    'subject': ?subject,
    'text': ?text,
  };
}

/// What `GET /index.json` answers.
class PagesIndex {
  const PagesIndex(this.samples);

  final List<PageSample> samples;

  /// Throws a [FormatException] saying what is wrong, in a sentence.
  static PagesIndex parse(String body) {
    Object? json;
    try {
      json = jsonDecode(body);
    } on FormatException {
      throw const FormatException('is not JSON.');
    }
    if (json is! Map || json['samples'] is! List) {
      throw const FormatException('has no "samples" list.');
    }
    var samples = <PageSample>[];
    var ids = <String>{};
    for (var (index, raw) in (json['samples'] as List).indexed) {
      if (raw is! Map) {
        throw FormatException('sample $index is not an object.');
      }
      var id = raw['id'];
      var path = raw['path'];
      if (id is! String || id.isEmpty) {
        throw FormatException('sample $index has no "id".');
      }
      if (id.contains('@')) {
        throw FormatException('"$id": an id cannot contain "@".');
      }
      if (path is! String || !path.startsWith('/')) {
        throw FormatException('"$id" has no "path" starting with "/".');
      }
      if (!ids.add(id)) throw FormatException('"$id" is listed twice.');
      List<PageViewport>? viewports;
      if (raw['viewports'] case List list) {
        viewports = [];
        for (var entry in list) {
          var viewport = PageViewport.fromJson(entry);
          if (viewport == null) {
            throw FormatException(
              '"$id" has a viewport that is not {"name", "width", "height"}.',
            );
          }
          viewports.add(viewport);
        }
        if (viewports.isEmpty) {
          throw FormatException('"$id" lists no viewports.');
        }
      }
      samples.add(
        PageSample(
          id: id,
          path: path,
          name: _string(raw['name']),
          group: _string(raw['group']),
          viewports: viewports,
          subject: _string(raw['subject']),
          text: _string(raw['text']),
        ),
      );
    }
    return PagesIndex(samples);
  }
}

String? _string(Object? value) => value is String ? value : null;
