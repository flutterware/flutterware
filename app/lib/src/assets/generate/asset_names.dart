/// Dart names for files, folders and font families.
///
/// A name has to survive whatever a designer called the file: acronyms,
/// numbers, accents, spaces, reserved words, a leading digit. The rules are
/// few and fixed, so a file keeps its name from one run to the next and a
/// reader can predict it from the file name alone:
///
/// - words split at anything that is not a letter, a digit or an apostrophe,
///   at a lower to upper change (`backArrow`), and before the last capital
///   of an acronym that starts a word (`HTMLParser` is `html` and `parser`);
/// - a digit never starts a word of its own, so `logo_2x` is `logo2x` and
///   `iPhone12Pro` stays `iPhone12Pro`;
/// - an acronym is one word, lower case after the first letter: `PDFs` is
///   `pdfs`, `DMSans` is `dmSans`;
/// - two numbers that would run together keep an underscore: `x86_64`;
/// - a name Dart would refuse, or one that starts with a digit, gets a `$`
///   in front: `$default`, `$3dView`.
library;

import 'package:diacritic/diacritic.dart';

/// The words in [name], in order, as they were written.
List<String> nameWords(String name) => [
  for (var chunk in removeDiacritics(
    name,
  ).replaceAll(_apostrophe, '').split(_separator))
    for (var word in chunk.split(_boundary))
      if (word.isNotEmpty) word,
];

/// A getter or constant name for [name]: `lowerCamelCase`, never reserved,
/// never empty.
String memberName(String name) {
  var id = _join(nameWords(name), upperFirst: false);
  if (id.isEmpty) return r'$unnamed';
  if (_startsWithDigit(id) || _taken.contains(id)) return '\$$id';
  return id;
}

/// [name] as the tail of a class name: `UpperCamelCase`, with numbers run
/// together, since nobody reads these.
String typeNamePart(String name) =>
    _join(nameWords(name), upperFirst: true, digitSeparator: '');

/// Names for [wanted], in order, made unique.
///
/// Each entry is a list of candidates, best first. An entry passes over a
/// candidate that another entry also wants first, unless it is its last, so
/// `logo.png` and `logo.svg` both move on to their second choice while a
/// folder, which has only one, keeps its name. A candidate already taken is
/// passed over too, and an entry with none left numbers its last one.
/// Deterministic for a given order, which keeps two runs identical.
List<String> uniqueNames(List<List<String>> wanted) {
  var used = <String>{};
  var firstChoices = <String, int>{};
  for (var candidates in wanted) {
    firstChoices.update(candidates.first, (n) => n + 1, ifAbsent: () => 1);
  }

  var names = <String>[];
  for (var candidates in wanted) {
    String? chosen;
    for (var (index, candidate) in candidates.indexed) {
      var isLast = index == candidates.length - 1;
      var contested = (firstChoices[candidate] ?? 0) > 1;
      if ((isLast || !contested) && !used.contains(candidate)) {
        chosen = candidate;
        break;
      }
    }
    if (chosen == null) {
      var base = candidates.last;
      var n = 2;
      while (used.contains('$base$n')) {
        n++;
      }
      chosen = '$base$n';
    }
    used.add(chosen);
    names.add(chosen);
  }
  return names;
}

String _join(
  List<String> words, {
  required bool upperFirst,
  String digitSeparator = '_',
}) {
  var out = StringBuffer();
  String? previous;
  for (var word in words) {
    var lower = word.toLowerCase();
    if (previous != null &&
        _endsWithDigit(previous) &&
        _startsWithDigit(lower)) {
      out.write(digitSeparator);
    }
    out.write(
      previous == null && !upperFirst
          ? lower
          : lower[0].toUpperCase() + lower.substring(1),
    );
    previous = lower;
  }
  return '$out';
}

bool _startsWithDigit(String s) => s.isNotEmpty && _digit.hasMatch(s[0]);
bool _endsWithDigit(String s) =>
    s.isNotEmpty && _digit.hasMatch(s[s.length - 1]);

final _digit = RegExp('[0-9]');
final _separator = RegExp('[^A-Za-z0-9]+');

/// Joins rather than separates: `it's` is `its`.
final _apostrophe = RegExp("['\u2019]");

/// Where a run of letters and digits splits into words:
///
/// - between a lower-case letter and a capital: `back|Arrow`;
/// - before a capital that starts a lower-case word, after a capital or a
///   digit: `HTML|Parser`, `iPhone12|Pro`, unless that word is a plural `s`
///   (`PDFs` is one word).
final _boundary = RegExp(
  '(?<=[a-z])(?=[A-Z])|(?<=[A-Z0-9])(?=[A-Z][a-z])(?![A-Z]s(?![a-z]))',
);

/// Names a member cannot have: Dart's reserved words and built-in identifiers,
/// and the members every object already has.
const _taken = {
  // Reserved words.
  'assert', 'break', 'case', 'catch', 'class', 'const', 'continue',
  'default', 'do', 'else', 'enum', 'extends', 'false', 'final', 'finally',
  'for', 'if', 'in', 'is', 'new', 'null', 'rethrow', 'return', 'super',
  'switch', 'this', 'throw', 'true', 'try', 'var', 'void', 'while', 'with',
  // Built-in identifiers and contextual keywords. Some are legal as a getter
  // name, but none reads well as one, and a `$` costs nothing.
  'abstract', 'as', 'async', 'await', 'base', 'covariant', 'deferred',
  'dynamic', 'export', 'extension', 'external', 'factory', 'function', 'get',
  'hide', 'implements', 'import', 'interface', 'late', 'library', 'mixin',
  'native', 'of', 'on', 'operator', 'part', 'patch', 'required', 'sealed',
  'set', 'show', 'static', 'sync', 'type', 'typedef', 'when', 'yield',
  // What `Object` already declares.
  'hashCode', 'noSuchMethod', 'runtimeType', 'toString',
};
