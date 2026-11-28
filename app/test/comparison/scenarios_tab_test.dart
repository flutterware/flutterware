import 'package:flutterware/comparison_report.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutterware_app/src/capture/settle.dart';
import 'package:flutterware_app/src/comparison/comparison_controller.dart';
import 'package:flutterware_app/src/comparison/shot_store.dart';
import 'package:flutterware_app/src/comparison/ui/merged_tree.dart';
import 'package:flutterware_app/src/comparison/ui/scenarios_tab.dart';
import 'package:flutterware_app/src/comparison/ui/step_page.dart';
import 'package:flutterware_app/src/ui/theme.dart';

/// The three verdicts reached **without replaying anything**, which is the
/// state the tab had no drawing for: `items` is empty by design, so the merged
/// tree drew nothing and picking the row looked like a row that would not open.
void main() {
  var settle = SettleRegistry();

  Future<void> pump(
    WidgetTester tester,
    List<ScenarioComparison> scenarios, {
    String? selected,
    ValueChanged<String>? onSelect,
  }) async {
    var half = ComparisonHalf(
      ComparisonHalfKind.scenarios,
      stage: HalfStage.done,
    );
    for (var scenario in scenarios) {
      half.addScenario(scenario);
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: Scaffold(
          body: ScenariosTab(
            half: half,
            store: _NoShots(),
            settle: settle,
            selected: selected,
            onSelect: onSelect ?? (_) {},
            header: const Text('THE VERDICT'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a skipped scenario says why there is nothing behind it', (
    tester,
  ) async {
    await pump(tester, [
      const ScenarioComparison.notRun(
        scenario: 'test/cart_test.dart#cart',
        state: ComparedState.skipped,
      ),
    ], selected: 'test/cart_test.dart#cart');

    expect(find.text('Not replayed'), findsOneWidget);
    expect(
      find.textContaining('Nothing that affects its pixels changed'),
      findsOneWidget,
    );
  });

  // On the wire it is `skipped`. Drawn as `skipped` — "nothing that decides
  // its pixels changed" — it would say the opposite of what happened.
  testWidgets('a scenario with no result says what happened, listed apart', (
    tester,
  ) async {
    await pump(tester, [
      const ScenarioComparison.notCompared(
        scenario: 'test/save_test.dart#save',
        inconclusive:
            'The base failed once and passed when replayed again: '
            'an error dialog was showing.',
        baseErrors: ['an error dialog was showing'],
      ),
    ], selected: 'test/save_test.dart#save');

    expect(find.text('NO RESULT · 1'), findsOneWidget);
    expect(find.text('no result'), findsNWidgets(2), reason: 'row and header');
    expect(find.text('No result on this machine'), findsOneWidget);
    expect(find.textContaining('The base failed once'), findsOneWidget);
    expect(find.text('Not replayed'), findsNothing);
  });

  testWidgets('a scenario only this branch has says so in its own words', (
    tester,
  ) async {
    await pump(tester, [
      const ScenarioComparison.notRun(
        scenario: 'test/cart_test.dart#cart',
        state: ComparedState.added,
      ),
    ], selected: 'test/cart_test.dart#cart');

    expect(find.text('Only on this branch'), findsOneWidget);
  });

  testWidgets('a scenario that was replayed still draws its tree', (
    tester,
  ) async {
    await pump(tester, [
      const ScenarioComparison(
        scenario: 'test/cart_test.dart#cart',
        state: ComparedState.changed,
        items: [ComparedItem(id: 'Cart', state: ComparedState.changed)],
        branches: [],
      ),
    ], selected: 'test/cart_test.dart#cart');

    expect(find.text('Not replayed'), findsNothing);
    expect(find.byKey(mergedTreeKey), findsOneWidget);
  });

  /// Pan is per flow. The canvas is unconstrained, so a place scrolled to
  /// in a long flow is blank canvas in a short one — the tree drawn off behind
  /// you, which reads as a flow that failed to draw.
  testWidgets('another flow opens as if it were the first', (tester) async {
    var cart = const ScenarioComparison(
      scenario: 'test/cart_test.dart#cart',
      state: ComparedState.changed,
      items: [ComparedItem(id: 'Cart', state: ComparedState.changed)],
      branches: [],
    );
    var login = const ScenarioComparison(
      scenario: 'test/login_test.dart#login',
      state: ComparedState.changed,
      items: [ComparedItem(id: 'Login', state: ComparedState.changed)],
      branches: [],
    );
    Matrix4 canvas() => tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!
        .value;

    // How the login flow opens on its own.
    await pump(tester, [login], selected: login.scenario);
    var fresh = canvas().clone();
    expect(fresh, isNot(Matrix4.identity()), reason: 'it is placed, not left');

    await pump(tester, [cart, login], selected: cart.scenario);
    tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!
        .value = Matrix4.identity()
      ..translateByDouble(-900.0, -600.0, 0, 1);
    await tester.pump();

    await pump(tester, [cart, login], selected: login.scenario);

    expect(canvas(), fresh);
  });

  // It opened at 100% in the pane's corner: the first frame clipped against
  // the list, the flow off the right edge, and nothing saying it would zoom.
  testWidgets('the flow opens inset and fitted, and fits on request', (
    tester,
  ) async {
    await pump(tester, [
      ScenarioComparison(
        scenario: 'test/cart_test.dart#cart',
        state: ComparedState.changed,
        items: [
          for (var n = 0; n < 12; n++)
            ComparedItem(id: 'Step $n', state: ComparedState.changed),
        ],
        branches: const [],
      ),
    ], selected: 'test/cart_test.dart#cart');
    Matrix4 canvas() => tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!
        .value;

    var opened = canvas();
    expect(opened.getTranslation().x, greaterThan(0));
    expect(find.byKey(mergedTreeZoomKey), findsOneWidget);

    await tester.tap(find.byTooltip('Fit to view'));
    await tester.pump();
    expect(
      canvas().getMaxScaleOnAxis(),
      lessThan(opened.getMaxScaleOnAxis()),
      reason: 'twelve steps are wider than the pane',
    );
  });

  testWidgets('opening a step and coming back lands where the canvas was', (
    tester,
  ) async {
    var scenarios = [
      const ScenarioComparison(
        scenario: 'test/cart_test.dart#cart',
        state: ComparedState.changed,
        items: [ComparedItem(id: 'Cart', state: ComparedState.changed)],
        branches: [],
      ),
    ];
    await pump(tester, scenarios, selected: 'test/cart_test.dart#cart');

    var panned = Matrix4.identity()..translateByDouble(-120.0, -80.0, 0, 1);
    tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .transformationController!
            .value =
        panned;
    await tester.pump();

    await pump(tester, scenarios, selected: 'test/cart_test.dart#cart/Cart');
    expect(find.byKey(stepPageKey), findsOneWidget);

    await pump(tester, scenarios, selected: 'test/cart_test.dart#cart');
    expect(
      tester
          .widget<InteractiveViewer>(find.byType(InteractiveViewer))
          .transformationController!
          .value,
      panned,
    );
  });

  // A page reading only `Menu` could be a step of any flow; and reading the
  // next step meant going back to the canvas to find it.
  testWidgets('a step says where it is, and walks to its neighbours', (
    tester,
  ) async {
    var picked = <String>[];
    var scenarios = [
      const ScenarioComparison(
        scenario: 'test/cart_test.dart#Checkout',
        state: ComparedState.changed,
        items: [
          ComparedItem(id: 'Cart', state: ComparedState.same),
          ComparedItem(id: 'Pay', state: ComparedState.changed),
          ComparedItem(id: 'Done', state: ComparedState.same),
        ],
        branches: [],
      ),
    ];

    await pump(
      tester,
      scenarios,
      selected: 'test/cart_test.dart#Checkout/Pay',
      onSelect: picked.add,
    );
    expect(find.text('Step 2 of 3 · Checkout'), findsOneWidget);

    await tester.tap(find.byKey(stepPreviousKey));
    await tester.tap(find.byKey(stepNextKey));
    expect(picked, [
      'test/cart_test.dart#Checkout/Cart',
      'test/cart_test.dart#Checkout/Done',
    ]);

    // At the end of the flow there is no next.
    picked.clear();
    await pump(
      tester,
      scenarios,
      selected: 'test/cart_test.dart#Checkout/Done',
      onSelect: picked.add,
    );
    await tester.tap(find.byKey(stepNextKey), warnIfMissed: false);
    expect(picked, isEmpty);
  });

  testWidgets('next change walks over the steps that did not change', (
    tester,
  ) async {
    var picked = <String>[];
    ComparedItem moved(String id) => ComparedItem.of(
      id: id,
      pixels: const PixelDiff(
        width: 40,
        height: 30,
        changedPixels: 300,
        comparedPixels: 1200,
        sizeChanged: false,
        clusters: [DiffRect(x: 0, y: 0, width: 10, height: 10, pixels: 300)],
      ),
    );
    ComparedItem logged(String id) => ComparedItem.of(
      id: id,
      headEvents: [
        {'channel': 'analytics', 'title': 'opened'},
      ],
    );
    const flow = 'test/cart_test.dart#Checkout';
    Future<void> at(String step, List<ComparedItem> items) => pump(
      tester,
      [
        ScenarioComparison(
          scenario: flow,
          state: ComparedState.changed,
          items: items,
          branches: const [],
        ),
      ],
      selected: '$flow/$step',
      onSelect: picked.add,
    );
    var items = [
      moved('Cart'),
      const ComparedItem(id: 'Tip', state: ComparedState.same),
      logged('Pay'),
      moved('Done'),
    ];

    await at('Cart', items);
    await tester.tap(find.byKey(stepPreviousChangeKey), warnIfMissed: false);
    expect(picked, isEmpty, reason: 'no change before the first');
    await tester.tap(find.byKey(stepNextChangeKey));
    // `Pay` only logged something, and a step that looks different is left.
    expect(picked, ['$flow/Done']);

    picked.clear();
    await at('Tip', items);
    await tester.tap(find.byKey(stepPreviousChangeKey));
    await tester.tap(find.byKey(stepNextChangeKey));
    expect(picked, ['$flow/Cart', '$flow/Done']);

    // Where no step looks different, every changed one is a stop.
    picked.clear();
    await at('Tip', [logged('Cart'), items[1], logged('Pay')]);
    await tester.tap(find.byKey(stepPreviousChangeKey));
    await tester.tap(find.byKey(stepNextChangeKey));
    expect(picked, ['$flow/Cart', '$flow/Pay']);
  });

  // `tap "Next"` three times is three steps under one label, and the walk
  // goes through the id: *Next* on the second one used to name the first
  // step to carry that label and open it, and the one after sent it back — on
  // a real 101-step flow the arrows never got past step 11.
  testWidgets('a repeated step walks on rather than back to the first', (
    tester,
  ) async {
    var picked = <String>[];
    var scenarios = [
      ScenarioComparison.fromJson({
        'id': 'test/cart_test.dart#Checkout',
        'state': 'same',
        'steps': [
          for (var _ in [1, 2, 3])
            {'id': 'tap "Next"', 'label': 'tap "Next"', 'state': 'same'},
        ],
      }),
    ];

    await pump(
      tester,
      scenarios,
      selected: 'test/cart_test.dart#Checkout/tap "Next" (2)',
      onSelect: picked.add,
    );
    expect(find.text('Step 2 of 3 · Checkout'), findsOneWidget);

    await tester.tap(find.byKey(stepNextKey));
    expect(picked, ['test/cart_test.dart#Checkout/tap "Next" (3)']);
  });

  // A scenario is named by whoever wrote it, and a name with a `/` in it —
  // `scenario('Contacts & collaboration / Create group')` — used to be cut in
  // half by the address parse. The flow still drew, because the lookup for the
  // scenario falls back; every step id parsed out of the tail matched nothing,
  // so tapping a step selected an address that resolved back to the canvas it
  // came from and the page did nothing at all.
  testWidgets('a scenario named with a slash still opens its steps', (
    tester,
  ) async {
    var scenarios = [
      const ScenarioComparison(
        scenario: 'test/cart_test.dart#Shop & basket / Create cart',
        state: ComparedState.changed,
        items: [ComparedItem(id: 'Cart', state: ComparedState.changed)],
        branches: [],
      ),
    ];

    await pump(
      tester,
      scenarios,
      selected: 'test/cart_test.dart#Shop & basket / Create cart',
    );
    expect(find.byKey(stepPageKey), findsNothing);

    await pump(
      tester,
      scenarios,
      selected: 'test/cart_test.dart#Shop & basket / Create cart/Cart',
    );
    expect(find.byKey(stepPageKey), findsOneWidget);
    expect(find.text('Cart'), findsOneWidget);
  });

  // The verdict is about the half. Drawn above the whole tab it stayed on
  // screen over a pushed page about one step, so a header reading `11 steps`
  // sat above a page describing one of them.
  group("the half's verdict", () {
    const one = ScenarioComparison(
      scenario: 'test/cart_test.dart#cart',
      state: ComparedState.changed,
      items: [ComparedItem(id: 'Cart', state: ComparedState.changed)],
      branches: [],
    );

    testWidgets('is drawn over the list', (tester) async {
      await pump(tester, [one], selected: 'test/cart_test.dart#cart');

      expect(find.text('THE VERDICT'), findsOne);
    });

    testWidgets('is not drawn over a pushed step', (tester) async {
      await pump(tester, [one], selected: 'test/cart_test.dart#cart/Cart');

      expect(find.byKey(stepPageKey), findsOne);
      expect(find.text('THE VERDICT'), findsNothing);
    });
  });
}

/// Every frame evicted — the store is not what these tests are about, and a
/// scenario that was never replayed has no frames to open anyway.
class _NoShots implements ShotStore {
  @override
  Future<Shot?> byKey(String key, {int? width}) async => null;

  @override
  Future<Shot?> byRef(FrameRef ref, {int? width}) async => null;
}
