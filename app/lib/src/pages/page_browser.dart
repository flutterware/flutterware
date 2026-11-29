import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutterware/plugins.dart';
// ignore: implementation_imports
import 'package:flutterware/src/inspect/node.dart';
import 'package:path/path.dart' as p;
import 'package:puppeteer/puppeteer.dart';
// ignore: implementation_imports
import 'package:puppeteer/src/downloader.dart' show userBrowserCachePath;

/// The Chrome for Testing every page is photographed with, on both sides of
/// every comparison: a picture is only comparable with one the same browser
/// drew.
const pagesChromeVersion = '156.0.8078.80';

/// One page, photographed.
class PageShot {
  const PageShot({
    required this.status,
    this.png,
    this.failure,
    this.texts = const [],
    this.tree,
    this.problems = const [],
  });

  /// The HTTP status the page answered, or 0 when it never answered.
  final int status;

  /// The whole page, as tall as it is. Null when it could not be drawn.
  final Uint8List? png;

  /// Why there is no picture.
  final String? failure;

  /// `document.body.innerText`, a line each.
  final List<String> texts;

  /// The accessibility tree: each node's role and name, nested.
  final InspectNode? tree;

  /// Console errors, uncaught exceptions and requests that failed, as one
  /// line each.
  final List<String> problems;

  bool get rendered => png != null;
}

/// The pinned Chrome, running headless.
class PageBrowser {
  PageBrowser._(this._browser);

  final Browser _browser;

  /// Where the pinned Chrome is kept: the user's cache, so every project and
  /// every worktree on the machine shares one download.
  static String get cachePath => userBrowserCachePath();

  /// Whether the pinned Chrome is already on this machine.
  static bool get installed =>
      Directory(p.join(cachePath, pagesChromeVersion)).existsSync();

  /// Starts the pinned Chrome, downloading it first when it is not here.
  ///
  /// [onProgress] hears one line before a download and one every tenth of it.
  static Future<PageBrowser> launch({
    void Function(String line)? onProgress,
  }) async {
    if (!installed) {
      onProgress?.call(
        'Downloading Chrome for Testing $pagesChromeVersion into $cachePath '
        '(once per machine)…',
      );
    }
    var lastTenth = -1;
    var chrome = await downloadChrome(
      version: pagesChromeVersion,
      cachePath: cachePath,
      onDownloadProgress: (received, total) {
        if (total <= 0) return;
        var tenth = received * 10 ~/ total;
        if (tenth == lastTenth) return;
        lastTenth = tenth;
        onProgress?.call('Downloading Chrome: ${tenth * 10}%');
      },
    );
    var browser = await puppeteer.launch(
      executablePath: chrome.executablePath,
      noSandboxFlag: Platform.isLinux,
      args: ['--hide-scrollbars', '--font-render-hinting=none'],
    );
    return PageBrowser._(browser);
  }

  /// Photographs [url] at [viewport]: loaded, its fonts ready, then the whole
  /// page.
  Future<PageShot> capture(Uri url, PageViewport viewport) async {
    var context = await _browser.createIncognitoBrowserContext();
    try {
      var page = await context.newPage();
      var problems = <String>[];
      void problem(String line) {
        if (!problems.contains(line)) problems.add(line);
      }

      var subscriptions = [
        page.onConsole.listen((message) {
          if (message.type == ConsoleMessageType.error) {
            problem('console: ${message.text ?? ''}'.trim());
          }
        }),
        page.onError.listen((error) {
          problem('uncaught: ${error.message ?? error}');
        }),
        page.onRequestFailed.listen((request) {
          problem(
            '${request.method} ${_shown(request.url, url)}: '
            '${request.failure ?? 'failed'}',
          );
        }),
        page.onResponse.listen((response) {
          if (response.status >= 400 && response.url != url.toString()) {
            problem(
              '${response.request.method} ${_shown(response.url, url)} '
              'answered ${response.status}',
            );
          }
        }),
      ];
      try {
        await page.setViewport(
          DeviceViewport(
            width: viewport.width,
            height: viewport.height,
            deviceScaleFactor: viewport.scale,
          ),
        );
        var response = await page.goto(
          url.toString(),
          wait: Until.load,
          timeout: const Duration(seconds: 30),
        );
        if (!response.ok) {
          var said = await _bodyText(page);
          return PageShot(
            status: response.status,
            failure:
                'answered ${response.status}'
                '${said.isEmpty ? '' : ': ${_firstLine(said)}'}',
            problems: problems,
          );
        }
        await page.evaluate<Object?>(
          '() => document.fonts.ready.then(() => true)',
        );
        var png = await page.screenshot(fullPage: true);
        var texts = _lines(await _bodyText(page));
        var tree = await page.accessibility.snapshot();
        return PageShot(
          status: response.status,
          png: png,
          texts: texts,
          tree: inspectNodeOfAx(tree),
          problems: problems,
        );
      } finally {
        for (var subscription in subscriptions) {
          await subscription.cancel();
        }
      }
    } on Exception catch (e) {
      return PageShot(status: 0, failure: 'could not be loaded: $e');
    } finally {
      await context.close();
    }
  }

  Future<void> close() => _browser.close();

  static Future<String> _bodyText(Page page) async =>
      await page.evaluate<String?>(
        '() => document.body ? document.body.innerText : ""',
      ) ??
      '';

  /// A URL on the page's own server shown as its path.
  static String _shown(String requested, Uri page) {
    var uri = Uri.tryParse(requested);
    if (uri == null || uri.origin != page.origin) return requested;
    return uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
  }

  static String _firstLine(String text) {
    var line = _lines(text).firstOrNull ?? '';
    return line.length > 120 ? '${line.substring(0, 120)}…' : line;
  }
}

List<String> _lines(String text) => [
  for (var line in text.split('\n'))
    if (line.trim() case var trimmed when trimmed.isNotEmpty) trimmed,
];

/// The accessibility tree as the widget tree's shape, so one diff reads both:
/// the role is the type, and `heading "Welcome" level 1` the description.
InspectNode inspectNodeOfAx(AXNode node, [String id = '0']) {
  var role = node.role ?? 'node';
  var name = node.name ?? '';
  var description = StringBuffer(role);
  if (name.isNotEmpty) description.write(' "$name"');
  if (node.level case var level?) description.write(' level $level');
  if (node.value case var value? when '$value'.isNotEmpty) {
    description.write(' value "$value"');
  }
  if (node.checked == AXNode.stateTrue) description.write(' checked');
  if (node.checked == AXNode.stateMixed) description.write(' mixed');
  if (node.selected) description.write(' selected');
  if (node.disabled) description.write(' disabled');
  if (node.expanded) description.write(' expanded');
  return InspectNode(
    id: id,
    type: role,
    description: '$description',
    children: [
      for (var (index, child) in node.children.indexed)
        inspectNodeOfAx(child, '$id.$index'),
    ],
  );
}
