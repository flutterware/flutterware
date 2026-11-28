import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutterware_app/src/comparison/ui/previews_tab.dart';
import 'package:flutterware_app/src/comparison/ui/scenarios_tab.dart';
import 'package:flutterware_app/src/comparison/web_viewer.dart';
import 'package:flutterware_app/src/ui/popover_menu.dart';
import 'package:flutterware_app/src/ui/theme.dart';

/// The exported page filters its list the way the panel does: a channel chip
/// narrows it there too.
void main() {
  const card = 'demo/card.dart#card';
  const list = 'demo/list.dart#list';
  const pay = 'test/pay_test.dart#Pay';
  const refund = 'test/refund_test.dart#Refund';

  const pixels = {
    'pixels': {'width': 4, 'height': 4, 'changed': 0.5},
  };
  const texts = {
    'texts': {
      'added': ['Pay'],
      'removed': ['Buy'],
    },
  };

  var index = jsonEncode({
    'base': 'abc123',
    'against': 'origin/master',
    'previews': {
      'items': [
        {'id': card, 'state': 'changed', 'channels': pixels},
        {'id': list, 'state': 'changed', 'channels': texts},
      ],
    },
    'scenarios': {
      'items': [
        {
          'id': pay,
          'state': 'changed',
          'steps': [
            {'id': 'Cart', 'state': 'changed', 'channels': pixels},
          ],
        },
        {
          'id': refund,
          'state': 'changed',
          'steps': [
            {'id': 'Refund', 'state': 'changed', 'channels': texts},
          ],
        },
      ],
    },
  });

  Future<void> open(WidgetTester tester, String tab, {String? raw}) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: ComparisonWebViewer(
          base: Uri.parse('http://host/page#$tab'),
          raw: raw ?? index,
          history: _History(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Text chip(WidgetTester tester, String label) =>
      tester.widget<Text>(find.text(label));

  testWidgets('a channel chip narrows the list to its rows', (tester) async {
    await open(tester, 'previews');

    await tester.tap(find.text('texts · 1 entry'));
    await tester.pumpAndSettle();

    expect(find.byKey(previewRowKey(list)), findsOneWidget);
    expect(find.byKey(previewRowKey(card)), findsNothing);
    expect(chip(tester, 'texts · 1 entry').style?.decoration, isNull);

    await tester.tap(find.text('texts · 1 entry'));
    await tester.pumpAndSettle();

    expect(find.byKey(previewRowKey(card)), findsOneWidget);
    expect(find.byKey(previewRowKey(list)), findsOneWidget);
  });

  testWidgets('a channel hidden from the filter menu is struck through, and '
      'its chip brings it back', (tester) async {
    await open(tester, 'previews');

    await tester.tap(find.text('Filter'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(PopoverMenuSurface),
        matching: find.text('texts'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(previewRowKey(list)), findsNothing);
    expect(find.byKey(previewRowKey(card)), findsOneWidget);
    // Struck through, keeping the count it hides.
    expect(
      chip(tester, 'texts · 1 entry').style?.decoration,
      TextDecoration.lineThrough,
    );

    // The menu closes first: its barrier takes the next tap.
    await tester.tapAt(const Offset(5, 895));
    await tester.pumpAndSettle();
    await tester.tap(find.text('texts · 1 entry'));
    await tester.pumpAndSettle();

    expect(find.byKey(previewRowKey(list)), findsOneWidget);
    expect(chip(tester, 'texts · 1 entry').style?.decoration, isNull);
  });

  testWidgets('hiding the shared change takes off same pictures with nothing '
      'else', (tester) async {
    const toast = 'demo/toast.dart#toast';
    const moved = 'demo/moved.dart#moved';
    var shared = jsonEncode({
      'base': 'abc123',
      'against': 'origin/master',
      'previews': {
        'items': [
          {'id': card, 'state': 'changed', 'channels': texts},
          {'id': list, 'state': 'changed', 'channels': texts},
          {
            'id': moved,
            'state': 'changed',
            'channels': {...texts, ...pixels},
          },
          {
            'id': toast,
            'state': 'changed',
            'channels': {
              ...texts,
              'events': {
                'added': ['analytics opened'],
                'removed': <String>[],
              },
            },
          },
        ],
      },
    });
    await open(tester, 'previews', raw: shared);
    expect(
      find.textContaining('same change in all 4 entries: “Buy” changed to'),
      findsOne,
    );

    await tester.tap(find.text('Hide same pictures'));
    await tester.pumpAndSettle();

    // The two that look the same and have nothing else are under the hidden
    // line, folded. One with another change stays, and so does one whose
    // picture changed.
    expect(find.byKey(previewRowKey(card)), findsNothing);
    expect(find.byKey(previewRowKey(list)), findsNothing);
    expect(find.byKey(previewRowKey(toast)), findsOneWidget);
    expect(find.byKey(previewRowKey(moved)), findsOneWidget);
    expect(find.text('2 hidden by rules'), findsOne);
    expect(find.text('2 entries hidden by 1 rule'), findsOne);

    // The menu says what is hidden, and takes it back.
    await tester.tap(find.text('Filter · 1'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(PopoverMenuSurface),
        matching: find.byIcon(Icons.close),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(previewRowKey(card)), findsOneWidget);
  });

  testWidgets('a narrowed flow list keeps the flows with such a step', (
    tester,
  ) async {
    await open(tester, 'scenarios');

    await tester.tap(find.text('texts · 1 step'));
    await tester.pumpAndSettle();

    expect(find.byKey(scenarioRowKey(refund)), findsOneWidget);
    expect(find.byKey(scenarioRowKey(pay)), findsNothing);
  });
}

class _History implements ViewerHistory {
  @override
  void replace(String fragment) {}

  @override
  void push(String fragment, {required String from}) {}

  @override
  String? get pushedFrom => null;

  @override
  void back() {}

  @override
  Stream<String> get changes => const Stream.empty();
}
