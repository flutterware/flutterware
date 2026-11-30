import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutterware/comparison_report.dart';

import 'finding_face.dart';
import 'property_name.dart';

/// One change a branch made, and the findings it shows up in.
///
/// A finding is a screen as a reader counts it: a preview entry, or a flow. One
/// change shows up in many of them — a widget put around the app is every
/// screen there is — and listed finding by finding a reader has to open them to
/// learn they are one thing.
class ChangeCause {
  const ChangeCause._(this.words, this.findings, this._facts);

  /// The change in plain words: `Badge added`, `“Buy” changed to “Pay”`.
  final String words;

  /// The findings it shows up in, as [causeFindingKey] names them.
  final Set<String> findings;

  final Set<_Fact> _facts;
}

/// Whether hiding [causes] takes [item] off a list: it looks the same, and
/// they name everything it says changed.
///
/// A picture that changed stays listed, since a cause names what the records
/// say and a picture can move for more than that. So does an item with no
/// change to name, such as one only this branch has.
bool causesHide(Iterable<ChangeCause> causes, ComparedItem item) {
  if (causes.isEmpty || !hasSamePicture(item)) return false;
  var facts = _factsOf(item);
  return facts.isNotEmpty &&
      facts.every((fact) => causes.any((cause) => cause._facts.contains(fact)));
}

/// A finding's name across every half.
String causeFindingKey(ComparedFinding finding) =>
    '${finding.half.name}/${finding.id}';

/// The changes that show up in two findings or more, the most widespread first.
///
/// Read off the facets every channel already records. Sizes are used only
/// where a finding has nothing better to say: a padding resizes every box
/// around it, and those boxes are where the change went, not what it was.
/// `system` events are left out, as they are from the verdict.
List<ChangeCause> sharedCauses(Iterable<ComparedFinding> findings) {
  var seen = <_Fact, Set<String>>{};
  for (var finding in findings) {
    var key = causeFindingKey(finding);
    for (var item in _changed(finding)) {
      for (var fact in _factsOf(item)) {
        (seen[fact] ??= {}).add(key);
      }
    }
  }
  var causes = _joined(seen)..removeWhere((cause) => cause.findings.length < 2);
  causes.sort((a, b) {
    var by = b.findings.length.compareTo(a.findings.length);
    if (by != 0) return by;
    by = a.rank.compareTo(b.rank);
    return by != 0 ? by : a.words.compareTo(b.words);
  });
  return [
    for (var cause in causes)
      ChangeCause._(cause.words, cause.findings, cause.facts),
  ];
}

/// What [finding] changed, in the words the shared changes use, and how many
/// more changes it has. The widest of [shared] it is part of is named where
/// there is one. Null when it records no change to name.
({String words, int more})? changeOf(
  ComparedFinding finding,
  List<ChangeCause> shared,
) {
  var key = causeFindingKey(finding);
  var own = _joined({
    for (var item in _changed(finding))
      for (var fact in _factsOf(item)) fact: {key},
  });
  if (own.isEmpty) return null;
  own.sort((a, b) {
    var by = a.rank.compareTo(b.rank);
    return by != 0 ? by : a.words.compareTo(b.words);
  });
  var widest = shared
      .where((cause) => cause.findings.contains(key))
      .firstOrNull;
  return (words: widest?.words ?? own.first.words, more: own.length - 1);
}

/// The entry or page, or the flow's changed steps.
List<ComparedItem> _changed(ComparedFinding finding) => [
  ?finding.item,
  for (var step in finding.scenario?.items ?? const <ComparedItem>[])
    if (isComparedFinding(step.state)) step,
];

/// What one line of a finding says, without the screen it says it on.
typedef _Fact = ({String kind, String at, String base, String head});

/// The widgets added and removed under each parent of one item, as facts: one
/// gone and one come under the same parent is one replaced by the other.
Iterable<_Fact> _comings(List<TreeDelta> deltas) sync* {
  var added = <String, List<String>>{};
  var removed = <String, List<String>>{};
  for (var delta in deltas) {
    var names = delta.path.split(' › ');
    var parent = names.sublist(0, names.length - 1).join(' › ');
    (delta.kind == TreeDeltaKind.added ? added : removed)
        .putIfAbsent(parent, () => [])
        .add(names.last);
  }
  for (var parent in {...added.keys, ...removed.keys}) {
    var came = added[parent] ?? const [];
    var went = removed[parent] ?? const [];
    if (came.length == 1 && went.length == 1) {
      yield (kind: 'replaced', at: '', base: went.single, head: came.single);
      continue;
    }
    for (var name in came) {
      yield (kind: 'tree+', at: '', base: '', head: name);
    }
    for (var name in went) {
      yield (kind: 'tree-', at: '', base: name, head: '');
    }
  }
}

Iterable<_Fact> _factsOf(ComparedItem item) {
  var facts = <_Fact>{};
  var texts = item.texts;
  for (var text in texts?.removed ?? const <String>[]) {
    facts.add((kind: 'text-', at: '', base: text, head: ''));
  }
  for (var text in texts?.added ?? const <String>[]) {
    facts.add((kind: 'text+', at: '', base: '', head: text));
  }

  var events = item.events;
  for (var line in events?.added ?? const <String>[]) {
    if (EventChannel.subchannelOf(line) == EventChannel.systemSubchannel) {
      continue;
    }
    facts.add((kind: 'event+', at: line, base: '', head: ''));
  }
  for (var line in events?.removed ?? const <String>[]) {
    if (EventChannel.subchannelOf(line) == EventChannel.systemSubchannel) {
      continue;
    }
    facts.add((kind: 'event-', at: line, base: '', head: ''));
  }
  for (var delta in events?.deltas ?? const <EventDelta>[]) {
    if (delta.subchannel == EventChannel.systemSubchannel) continue;
    facts.add((
      kind: 'event~',
      at: '${delta.subchannel} ${delta.title}',
      base: delta.property ?? '',
      head: '',
    ));
  }

  var tree = item.tree;
  if (tree != null && !tree.skewed) {
    // A label that changed is said once, by the texts.
    bool saidByTexts(String? name) =>
        texts != null && (name?.startsWith('Text(') ?? false);
    var layout = <TreeDelta>[];
    facts.addAll(
      _comings([
        for (var delta in tree.diff.deltas)
          if ((delta.kind == TreeDeltaKind.added ||
                  delta.kind == TreeDeltaKind.removed) &&
              !saidByTexts(delta.path.split(' › ').last))
            delta,
      ]),
    );
    for (var delta in tree.diff.deltas) {
      switch (delta.kind) {
        case TreeDeltaKind.added || TreeDeltaKind.removed:
          break;
        case TreeDeltaKind.changed:
          switch (delta.property) {
            case 'wrapper':
              facts.add((
                kind: delta.head != null ? 'wrapped' : 'unwrapped',
                at: '',
                base: delta.base ?? '',
                head: delta.head ?? '',
              ));
            case 'widget' || 'description' || 'key':
              if (saidByTexts(delta.base) || saidByTexts(delta.head)) continue;
              // A preview records no texts of its own: its changed words are
              // read off the tree, and said the way a step says them.
              if ((_words(delta.base), _words(delta.head)) case (
                var was?,
                var now?,
              )) {
                facts
                  ..add((kind: 'text-', at: '', base: was, head: ''))
                  ..add((kind: 'text+', at: '', base: '', head: now));
                continue;
              }
              facts.add((
                kind: delta.property!,
                at: '',
                base: delta.base ?? '',
                head: delta.head ?? '',
              ));
            case 'size':
              layout.add(delta);
          }
        case TreeDeltaKind.shifted:
          break;
      }
    }
    // Only where nothing else speaks for this item, and only the first size
    // line: `TreeDiff` orders them cause first. A position or a constraint
    // moving is where a change went, and says nothing on its own.
    if (facts.isEmpty && layout.isNotEmpty) {
      var first = layout.first;
      facts.add((
        kind: 'size',
        at: first.path.split(' › ').last,
        base: first.base ?? '',
        head: first.head ?? '',
      ));
    }
  }
  return facts;
}

typedef _Cause = ({
  String words,
  Set<String> findings,
  Set<_Fact> facts,
  int rank,
});

/// [seen] with the two halves of one change put together.
///
/// A widget added where others were removed is one replacement, and a word
/// that went wherever another came is one word changed. Only where the facts
/// themselves say so: two changes that merely share their screens stay two.
List<_Cause> _joined(Map<_Fact, Set<String>> seen) {
  var causes = <_Cause>[];
  var used = <_Fact>{};

  var widest = seen.keys.toList()
    ..sort((a, b) => seen[b]!.length.compareTo(seen[a]!.length));

  // A widget that came is one change wherever it came, in another's place or
  // not: one wrapper put around every screen took a different one's place on
  // each.
  var arrivals = <String, List<_Fact>>{};
  for (var fact in widest) {
    if (fact.kind == 'replaced' || fact.kind == 'tree+') {
      (arrivals[fact.head] ??= []).add(fact);
    }
  }
  for (var MapEntry(key: name, value: facts) in arrivals.entries) {
    used.addAll(facts);
    var findings = {for (var fact in facts) ...seen[fact]!};
    var took = [
      for (var fact in facts)
        if (fact.kind == 'replaced') fact,
    ];
    var replacing = {for (var fact in took) ...seen[fact]!};
    String words;
    // Said as a replacement where it mostly is one.
    if (replacing.length * 2 < findings.length) {
      words = '${_short(name)} added';
    } else {
      var (:base, :head) = aroundDifference(took.first.base, name);
      // One widget's place, give or take: name it alone.
      words = seen[took.first]!.length * 4 >= replacing.length * 3
          ? '$base replaced by $head'
          : '$head in place of $base and ${took.length - 1} more';
    }
    causes.add((
      words: words,
      findings: findings,
      facts: facts.toSet(),
      rank: 0,
    ));
  }

  for (var fact in widest) {
    if (fact.kind != 'text-' || used.contains(fact)) continue;
    var twins = [
      for (var other in widest)
        if (other.kind == 'text+' &&
            !used.contains(other) &&
            _same(seen[fact]!, seen[other]!))
          other,
    ];
    var others = widest.where(
      (other) =>
          other.kind == 'text-' &&
          other != fact &&
          _same(seen[fact]!, seen[other]!),
    );
    if (twins.length != 1 || others.isNotEmpty) continue;
    used
      ..add(fact)
      ..add(twins.single);
    var (:base, :head) = aroundDifference(fact.base, twins.single.head);
    causes.add((
      words: '“$base” changed to “$head”',
      findings: seen[fact]!,
      facts: {fact, twins.single},
      rank: 1,
    ));
  }

  for (var fact in widest) {
    if (used.contains(fact)) continue;
    var (words, rank) = switch (fact.kind) {
      'wrapped' => ('${_short(fact.head)} put around a widget', 0),
      'unwrapped' => ('${_short(fact.base)} taken from around a widget', 0),
      'widget' => (_pair(fact, 'replaced by'), 0),
      'text-' => ('${_quoted(fact.base)} gone', 1),
      'text+' => ('${_quoted(fact.head)} new', 1),
      'event+' => ('${_short(fact.at)}: new event', 2),
      'event-' => ('${_short(fact.at)}: event gone', 2),
      'event~' => (
        '${_short(fact.at)}: ${shortProperty(fact.base)} changed',
        2,
      ),
      'tree-' => ('${_short(fact.base)} removed', 3),
      'description' || 'key' => (_pair(fact, 'changed to'), 4),
      _ => ('${_short(fact.at)} resized from ${fact.base} to ${fact.head}', 5),
    };
    causes.add((
      words: words,
      findings: seen[fact]!,
      facts: {fact},
      rank: rank,
    ));
  }
  return causes;
}

/// The words of a `Text("…")` description, or null for any other widget.
String? _words(String? description) =>
    description == null ? null : _text.firstMatch(description)?.group(1);

final _text = RegExp(r'^Text\("(.*)"\)', dotAll: true);

bool _same(Set<String> a, Set<String> b) =>
    a.length == b.length && a.containsAll(b);

/// A widget's name or an event's title, short enough for one line of a list.
String _short(String value) {
  var line = value.split('\n').first;
  return line.length <= _line ? line : '${line.substring(0, _line - 1)}…';
}

String _quoted(String text) => '“${_short(text)}”';

String _pair(_Fact fact, String change) {
  var (:base, :head) = aroundDifference(fact.base, fact.head);
  return '$base $change $head';
}

/// The longest a name or a text is printed in one line of a list.
const _line = 48;

/// What two texts share that is kept around their change, at the least.
const _context = 16;

/// [base] and [head] for one line of a list each, cut to where they differ.
///
/// Cut from the start, as one name is, a long text that changed near its end
/// reads as the same text twice. So the start and the end they share are left
/// out, a `…` in their place, and the words either side of the change are kept
/// to read it by. Both cuts start at the same place, then differ in their first
/// changed letter or in their length. Texts that fit are left whole, and a line
/// break reads as `↵`.
({String base, String head}) aroundDifference(String base, String head) {
  var was = _flat(base).runes.toList();
  var now = _flat(head).runes.toList();
  if (was.length <= _line && now.length <= _line) {
    return (base: String.fromCharCodes(was), head: String.fromCharCodes(now));
  }
  var shorter = math.min(was.length, now.length);
  var lead = 0;
  while (lead < shorter && was[lead] == now[lead]) {
    lead++;
  }
  var trail = 0;
  while (trail < shorter - lead &&
      was[was.length - 1 - trail] == now[now.length - 1 - trail]) {
    trail++;
  }

  var changed = math.max(was.length, now.length) - lead - trail;
  var room = math.max(_line - changed, _context);
  var before = math.min(lead, room ~/ 2);
  var after = math.min(trail, room - before);
  before = math.min(lead, room - after);

  // Cut between words where that keeps most of the context.
  var from = lead - before;
  if (from > 0) from = _spaceAfter(was, from, before ~/ 2) ?? from;
  var shared = was.sublist(was.length - trail);
  var end = after;
  if (after > 0 && after < trail) {
    end = (_spaceBefore(shared, after, after ~/ 2) ?? after - 1) + 1;
  }

  String cut(List<int> text) {
    var part = text.sublist(lead, text.length - trail);
    var room = _line - (lead - from);
    var kept = part.length + end <= room + 1
        ? [...part, ...shared.sublist(0, end)]
        : part.sublist(
            0,
            (_spaceBefore(part, room, room ~/ 2) ?? room - 1) + 1,
          );
    return [
      if (from > 0) '…',
      String.fromCharCodes(text.sublist(from, lead)),
      String.fromCharCodes(kept),
      if (kept.length < text.length - lead) '…',
    ].join();
  }

  return (base: cut(was), head: cut(now));
}

String _flat(String text) => text.replaceAll('\n', ' ↵ ');

const _space = 0x20;

/// The first space in [text] from [from], no more than [within] further on.
int? _spaceAfter(List<int> text, int from, int within) {
  for (var i = from; i <= from + within && i < text.length; i++) {
    if (text[i] == _space) return i;
  }
  return null;
}

/// The last space in [text] at [to] or before, no more than [within] back.
int? _spaceBefore(List<int> text, int to, int within) {
  for (var i = math.min(to, text.length - 1); i >= to - within; i--) {
    if (text[i] == _space) return i;
  }
  return null;
}
