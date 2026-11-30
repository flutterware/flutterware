import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutterware/run_guest.dart' show GuestDrive;
import 'package:flutterware/src/router_outlet/path.dart';
import 'package:flutterware/src/router_outlet/router_outlet.dart';
import 'package:flutterware/src/router_outlet/router_root.dart';
import 'package:flutterware/src/router_outlet/url_source.dart';
import 'package:flutterware/src/router_outlet/url_source_fake.dart';

void main() {
  Widget app(UrlSourceFake source) {
    return RouterRoot(
      urlSource: source,
      child: RouterOutlet({
        'detail/:id': (c) => _RouteState(id: c['id']),
        '': (c) => const Text('home', textDirection: TextDirection.ltr),
      }),
    );
  }

  testWidgets('changing a path argument tears down the route state', (
    tester,
  ) async {
    var source = UrlSourceFake(initial: PagePath('/detail/1'));
    await tester.pumpWidget(app(source));
    expect(find.text('init:1 current:1'), findsOneWidget);

    source.go(PagePath('/detail/2'));
    await tester.pump();
    expect(find.text('init:2 current:2'), findsOneWidget);
  });

  testWidgets('changing only query parameters keeps the route state', (
    tester,
  ) async {
    var source = UrlSourceFake(initial: PagePath('/detail/1'));
    await tester.pumpWidget(app(source));
    expect(find.text('init:1 current:1'), findsOneWidget);

    source.go(PagePath('/detail/1?tab=2'));
    await tester.pump();
    expect(find.text('init:1 current:1'), findsOneWidget);
  });

  testWidgets('navigating to another route swaps the widget', (tester) async {
    var source = UrlSourceFake(initial: PagePath('/detail/1'));
    await tester.pumpWidget(app(source));

    source.go(PagePath.root);
    await tester.pump();
    expect(find.text('home'), findsOneWidget);

    source.go(PagePath('/detail/3'));
    await tester.pump();
    expect(find.text('init:3 current:3'), findsOneWidget);
  });

  group('a redirect from onNotFound', () {
    Widget redirecting(UrlSource source) {
      return RouterRoot(
        urlSource: source,
        child: RouterOutlet({
          'home': (_) => const Text('home', textDirection: TextDirection.ltr),
          'detail/:id': (c) => _RouteState(id: c['id']),
          'admin': (_) => RouterOutlet({
            'users': (_) =>
                const Text('users', textDirection: TextDirection.ltr),
          }, onNotFound: (_) => 'users'),
        }, onNotFound: (_) => '/home'),
      );
    }

    testWidgets('takes the place of the address that matched nothing', (
      tester,
    ) async {
      var source = _HistorySource(PagePath('/detail/1'));
      await tester.pumpWidget(redirecting(source));

      source.go(PagePath('/nowhere'));
      await tester.pumpAndSettle();
      expect(find.text('home'), findsOneWidget);
      expect(source.entries, [PagePath('/detail/1'), PagePath('/home')]);

      source.back();
      await tester.pumpAndSettle();
      expect(source.current, PagePath('/detail/1'));
      expect(find.text('init:1 current:1'), findsOneWidget);
    });

    testWidgets('takes the place of the address the app opens on', (
      tester,
    ) async {
      var source = _HistorySource(PagePath.root);
      await tester.pumpWidget(redirecting(source));
      await tester.pumpAndSettle();

      expect(find.text('home'), findsOneWidget);
      expect(source.entries, [PagePath('/home')]);
    });

    testWidgets('from a nested outlet resolves against its parent', (
      tester,
    ) async {
      var source = _HistorySource(PagePath('/home'));
      await tester.pumpWidget(redirecting(source));

      source.go(PagePath('/admin'));
      await tester.pumpAndSettle();
      expect(find.text('users'), findsOneWidget);
      expect(source.entries, [PagePath('/home'), PagePath('/admin/users')]);

      source.back();
      await tester.pumpAndSettle();
      expect(find.text('home'), findsOneWidget);
    });
  });

  group('a route the platform pushes', () {
    tearDown(() => GuestDrive.navigator = null);

    testWidgets('moves the source, query string included', (tester) async {
      var source = UrlSourceFake(initial: PagePath('/detail/1'));
      await tester.pumpWidget(app(source));

      var taken = await _pushRoute(tester, '/detail/7?tab=2');
      await tester.pump();

      expect(taken, isTrue);
      expect(source.current, PagePath('/detail/7?tab=2'));
      expect(find.text('init:7 current:7'), findsOneWidget);
    });

    testWidgets('is no longer taken once the root is gone', (tester) async {
      await tester.pumpWidget(app(UrlSourceFake(initial: PagePath.root)));
      await tester.pumpWidget(const SizedBox());

      var taken = await _pushRoute(tester, '/detail/8');

      expect(taken, isFalse);
    });
  });

  group('the drive navigate handler', () {
    tearDown(() => GuestDrive.navigator = null);

    testWidgets('is registered by RouterRoot and moves the source', (
      tester,
    ) async {
      var source = UrlSourceFake(initial: PagePath('/detail/1'));
      await tester.pumpWidget(app(source));

      GuestDrive.navigator!('/detail/2?tab=3');
      await tester.pump();

      expect(source.current, PagePath('/detail/2?tab=3'));
      expect(source.current.queryParameters, {'tab': '3'});
      expect(find.text('init:2 current:2'), findsOneWidget);

      // A relative route is taken from the root, the way the URL carries it.
      GuestDrive.navigator!('detail/4');
      await tester.pump();
      expect(find.text('init:4 current:4'), findsOneWidget);
    });

    testWidgets('follows the source a RouterRoot is given', (tester) async {
      var first = UrlSourceFake(initial: PagePath.root);
      var second = UrlSourceFake(initial: PagePath.root);
      await tester.pumpWidget(app(first));
      await tester.pumpWidget(app(second));

      GuestDrive.navigator!('/detail/5');
      await tester.pump();

      expect(second.current, PagePath('/detail/5'));
      expect(first.current, PagePath.root);
    });

    testWidgets('survives a replacement root and leaves with the last one', (
      tester,
    ) async {
      // A new root's initState runs before the old root's dispose, so the old
      // one must not clear a slot that is no longer its own.
      var first = UrlSourceFake(initial: PagePath.root);
      var second = UrlSourceFake(initial: PagePath.root);
      await tester.pumpWidget(
        KeyedSubtree(key: UniqueKey(), child: app(first)),
      );
      await tester.pumpWidget(
        KeyedSubtree(key: UniqueKey(), child: app(second)),
      );

      expect(GuestDrive.navigator, isNotNull);
      GuestDrive.navigator!('/detail/6');
      await tester.pump();
      expect(second.current, PagePath('/detail/6'));

      await tester.pumpWidget(const SizedBox());
      expect(GuestDrive.navigator, isNull);
    });
  });
}

/// What the engine sends when the platform opens the app on a link.
Future<bool> _pushRoute(WidgetTester tester, String location) async {
  var channel = SystemChannels.navigation;
  var reply = Completer<bool>();
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    channel.name,
    channel.codec.encodeMethodCall(
      MethodCall('pushRouteInformation', {'location': location, 'state': null}),
    ),
    (data) => reply.complete(
      data != null && channel.codec.decodeEnvelope(data) == true,
    ),
  );
  return reply.future;
}

/// A source with a browser's history: [go] adds an entry, `replace: true`
/// overwrites the current one, and [back] returns to the one before.
/// [UrlSourceFake] keeps no history, so a push and a replace look the same
/// to it.
class _HistorySource implements UrlSource {
  final entries = <PagePath>[];
  final _onChange = StreamController<PagePath>.broadcast();

  _HistorySource(PagePath initial) {
    entries.add(initial);
  }

  @override
  PagePath get current => entries.last;

  @override
  Stream<PagePath> get onChange => _onChange.stream;

  @override
  void go(PagePath path, {bool replace = false}) {
    if (path.equalsWithExtra(current)) return;
    if (replace) {
      entries.last = path;
    } else {
      entries.add(path);
    }
    _onChange.add(path);
  }

  void back() {
    entries.removeLast();
    _onChange.add(current);
  }

  @override
  void dispose() => _onChange.close();
}

class _RouteState extends StatefulWidget {
  final String id;

  const _RouteState({required this.id});

  @override
  State<_RouteState> createState() => _RouteStateState();
}

class _RouteStateState extends State<_RouteState> {
  // Captured once: only survives navigation if the State is reused.
  late final String initialId = widget.id;

  @override
  Widget build(BuildContext context) {
    return Text(
      'init:$initialId current:${widget.id}',
      textDirection: TextDirection.ltr,
    );
  }
}
