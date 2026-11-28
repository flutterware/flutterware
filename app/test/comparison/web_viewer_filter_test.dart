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

  Future<void> open(WidgetTester tester, String tab) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: ComparisonWebViewer(
          base: Uri.parse('http://host/page#$tab'),
          raw: index,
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
