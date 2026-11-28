import 'package:flutter_test/flutter_test.dart';
import 'package:flutterware/comparison_report.dart';
import 'package:flutterware_app/src/comparison/causes.dart';

/// What a branch did, said once rather than once per screen it touched.
void main() {
  ComparedFinding screen(
    String id, {
    List<TreeDelta> tree = const [],
    TextChannel? texts,
    List<String> events = const [],
  }) => ComparedFinding(
    id: id,
    half: ComparedHalfKind.previews,
    state: ComparedState.changed,
    preview: ComparedItem(
      id: id,
      state: ComparedState.changed,
      tree: TreeChannel(TreeDiff(tree)),
      texts: texts,
      events: EventChannel(added: events, removed: const []),
    ),
  );

  TreeDelta added(String path) =>
      TreeDelta(kind: TreeDeltaKind.added, path: path, head: 'x');
  TreeDelta removed(String path) =>
      TreeDelta(kind: TreeDeltaKind.removed, path: path, base: 'x');
  TreeDelta changed(String path, String property, String? base, String? head) =>
      TreeDelta(
        kind: TreeDeltaKind.changed,
        path: path,
        property: property,
        base: base,
        head: head,
      );

  String line(ChangeCause cause) => '${cause.findings.length} ${cause.words}';

  test('a widget swapped on every screen is one change', () {
    var causes = sharedCauses([
      for (var id in ['a', 'b', 'c'])
        screen(
          id,
          tree: [
            added('$id › Shell › Row › Region'),
            removed('$id › Shell › Row › Column'),
          ],
        ),
    ]);

    expect(causes.map(line), ['3 Column replaced by Region']);
  });

  test('a removal elsewhere is not what the addition replaced', () {
    var causes = sharedCauses([
      for (var id in ['a', 'b', 'c', 'd'])
        screen(
          id,
          tree: [
            added('$id › Shell › Row › Badge'),
            if (id == 'a') removed('$id › Shell › Row › Divider'),
          ],
        ),
    ]);

    expect(causes.map(line), ['4 Badge added']);
  });

  test('a wrapper is named, whatever it wraps on each screen', () {
    var causes = sharedCauses([
      for (var screenName in ['Menu', 'Cart'])
        screen(
          screenName,
          tree: [changed('App › $screenName', 'wrapper', null, 'Frame')],
        ),
    ]);

    expect(causes.map(line), ['2 Frame put around a widget']);
  });

  test('a word changed is one change, from a step or from a preview', () {
    var causes = sharedCauses([
      screen(
        'a',
        texts: const TextChannel(added: ['St'], removed: ['Street']),
      ),
      screen(
        'b',
        tree: [
          changed(
            'b › Text("St")',
            'description',
            'Text("Street")',
            'Text("St")',
          ),
        ],
      ),
    ]);

    expect(causes.map(line), ['2 “Street” changed to “St”']);
  });

  test(
    'the widest change comes first, and what one screen did is not shared',
    () {
      var causes = sharedCauses([
        screen('a', events: ['analytics opened', 'log once']),
        screen('b', events: ['analytics opened']),
        screen(
          'c',
          events: ['analytics opened', 'system flutter/textinput'],
          tree: [added('c › Badge')],
        ),
        screen('d', tree: [added('c › Badge')]),
      ]);

      expect(causes.map(line), [
        '3 analytics opened: new event',
        '2 Badge added',
      ]);
    },
  );

  test('sizes speak only where nothing else does', () {
    var causes = sharedCauses([
      for (var id in ['a', 'b'])
        screen(
          id,
          tree: [
            changed('$id › Icon', 'offset', '0,0', '4,0'),
            changed('$id › SizedBox', 'size', '16×24', '20×24'),
          ],
        ),
    ]);

    expect(causes.map(line), ['2 SizedBox resized from 16×24 to 20×24']);
  });
}
