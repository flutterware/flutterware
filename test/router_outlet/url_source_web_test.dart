@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutterware/src/router_outlet/path.dart';
import 'package:flutterware/src/router_outlet/url_source_web.dart';
import 'package:web/web.dart' as web;

void main() {
  // A Flutter web app served under a path has a `<base href>` pointing at its
  // asset folder, and a relative URL handed to the history API resolves
  // against it. The page this test runs in has none, so one is planted.
  late String href;
  late web.HTMLBaseElement base;

  setUp(() {
    href = web.window.location.href;
    base = web.HTMLBaseElement()
      ..href = '${web.window.location.origin}/assets/';
    web.document.head!.append(base);
  });

  tearDown(() {
    base.remove();
    web.window.history.replaceState(null, '', href);
  });

  test('go with replace overwrites the entry and keeps the page path', () {
    var source = UrlSourceWeb();
    var pathname = web.window.location.pathname;
    var search = web.window.location.search;
    var length = web.window.history.length;
    expect(web.document.baseURI, endsWith('/assets/'));

    source.go(PagePath('/detail/1?tab=2'), replace: true);

    expect(web.window.location.pathname, pathname);
    expect(web.window.location.search, search);
    expect(web.window.location.hash, '#/detail/1?tab=2');
    expect(web.window.history.length, length);
    source.dispose();
  });

  test('once disposed, no longer follows the address', () async {
    var source = UrlSourceWeb();
    source.dispose();

    var moved = Completer<void>();
    // Its own listener would run before this one, and throw.
    web.window.addEventListener(
      'hashchange',
      () {
        moved.complete();
      }.toJS,
      web.AddEventListenerOptions(once: true),
    );
    web.window.location.hash = '/elsewhere';
    await moved.future;

    expect('${source.current}', isNot('/elsewhere'));
  });
}
