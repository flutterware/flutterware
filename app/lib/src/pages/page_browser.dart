import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutterware/plugins.dart';
// ignore: implementation_imports
import 'package:flutterware/src/inspect/node.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:puppeteer/puppeteer.dart';
// ignore: implementation_imports
import 'package:puppeteer/src/downloader.dart'
    show BrowserPlatform, ensureBrowserDownloaded, userBrowserCachePath;

/// The Chrome for Testing version every page is photographed with, on both
/// sides of every comparison: a picture is only comparable with one the same
/// browser drew.
const pagesChromeVersion = '156.0.8078.80';

/// Why the browser can photograph nothing more: it exited, its connection
/// closed, or it stopped answering.
class PageBrowserStopped implements Exception {
  PageBrowserStopped(this.reason);

  final String reason;

  @override
  String toString() => 'the browser stopped: $reason';
}

/// One call to the browser that did not answer in time.
class _NoAnswer implements Exception {
  _NoAnswer(this.what, this.after);

  final String what;
  final Duration after;

  @override
  String toString() => '$what did not answer in ${after.inSeconds}s';
}

/// One page, photographed.
class PageShot {
  const PageShot({
    required this.status,
    this.png,
    this.failure,
    this.texts = const [],
    this.tree,
    this.problems = const [],
    this.browserStopped = false,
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

  /// Whether there is no picture because the browser stopped, which says
  /// nothing about the page.
  final bool browserStopped;

  bool get rendered => png != null;
}

/// chrome-headless-shell of the pinned Chrome for Testing.
///
/// The headless shell rather than Chrome: Chrome, even headless, needs a
/// display, and a macOS account that is logged in but not on screen (a CI
/// runner started as a launch agent) has none. There Chrome dies once a
/// browser context is closed. The shell draws without one.
class PageBrowser {
  PageBrowser._(this._browser, this._process) {
    _died.future.ignore();
    unawaited(
      _process.exitCode.then((code) => _stop('it exited with code $code')),
    );
    unawaited(
      _browser.disconnected.then(
        (_) => _stop('its connection closed'),
        onError: (Object _) => _stop('its connection closed'),
      ),
    );
  }

  final Browser _browser;
  final Process _process;
  final _died = Completer<Never>();
  var _closing = false;

  /// Why this browser can photograph nothing more, or null while it can.
  String? get stopped => _stopped;
  String? _stopped;

  /// Where the headless shell is kept: the user's cache, beside puppeteer's
  /// own downloads, so every project and worktree on the machine shares one.
  static String get cachePath =>
      p.join(p.dirname(userBrowserCachePath()), 'chrome-headless-shell');

  static String get _folder =>
      'chrome-headless-shell-${BrowserPlatform.current.folder}';

  static String get _executableInVersion => p.join(
    _folder,
    Platform.isWindows ? 'chrome-headless-shell.exe' : 'chrome-headless-shell',
  );

  /// The pinned headless shell, downloaded or not.
  static String get executable =>
      p.join(cachePath, pagesChromeVersion, _executableInVersion);

  static bool get installed => File(executable).existsSync();

  /// Starts the pinned headless shell, downloading it first when it is not
  /// here.
  ///
  /// [onProgress] hears one line before a download and one every tenth of
  /// it. Throws [PageBrowserStopped] when it does not start in [timeout].
  static Future<PageBrowser> launch({
    void Function(String line)? onProgress,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    var shell = await _download(onProgress);
    Browser browser;
    try {
      browser = await puppeteer
          .launch(
            executablePath: shell,
            noSandboxFlag: Platform.isLinux,
            args: ['--hide-scrollbars', '--font-render-hinting=none'],
            // A page target is opened per photograph. Waiting for the first
            // one has no deadline, and a browser that dies while starting
            // never sends it.
            waitForInitialPage: false,
            timeout: timeout,
          )
          .timeout(timeout + const Duration(seconds: 10));
    } on TimeoutException {
      throw PageBrowserStopped('it did not start in ${timeout.inSeconds}s');
    } on Exception catch (e) {
      throw PageBrowserStopped('it did not start: $e');
    }
    return PageBrowser._(browser, browser.process!);
  }

  static Future<String> _download(
    void Function(String line)? onProgress,
  ) async {
    if (!installed) {
      onProgress?.call(
        'Downloading chrome-headless-shell $pagesChromeVersion into '
        '$cachePath (once per machine)…',
      );
    }
    var info = await ensureBrowserDownloaded(
      cachePath: cachePath,
      version: pagesChromeVersion,
      executableRelPath: _executableInVersion,
      download: (partial) async {
        var platform = BrowserPlatform.current.folder;
        var zip = File(p.join(partial, '$_folder.zip'));
        await _fetch(
          Uri.parse(
            'https://storage.googleapis.com/chrome-for-testing-public/'
            '$pagesChromeVersion/$platform/$_folder.zip',
          ),
          zip,
          onProgress,
        );
        var unzipped = Platform.isWindows
            ? await Process.run('tar', ['-xf', zip.path, '-C', partial])
            : await Process.run('unzip', ['-q', zip.path, '-d', partial]);
        if (unzipped.exitCode != 0) {
          throw Exception(
            'could not unzip ${zip.path}: ${unzipped.stderr}'.trim(),
          );
        }
        zip.deleteSync();
        var shell = File(p.join(partial, _executableInVersion));
        if (!shell.existsSync()) {
          throw Exception('the download has no $_executableInVersion');
        }
        if (!Platform.isWindows) {
          await Process.run('chmod', ['+x', shell.path]);
        }
      },
    );
    return info.executablePath;
  }

  static Future<void> _fetch(
    Uri url,
    File into,
    void Function(String line)? onProgress,
  ) async {
    var client = http.Client();
    try {
      var response = await client
          .send(http.Request('GET', url))
          .timeout(const Duration(seconds: 60));
      if (response.statusCode != 200) {
        throw Exception('GET $url answered ${response.statusCode}');
      }
      var total = response.contentLength ?? 0;
      var received = 0;
      var lastTenth = -1;
      await response.stream
          // A download that stalls fails, rather than holding the run.
          .timeout(const Duration(seconds: 60))
          .map((chunk) {
            received += chunk.length;
            if (total > 0) {
              var tenth = received * 10 ~/ total;
              if (tenth != lastTenth) {
                lastTenth = tenth;
                onProgress?.call(
                  'Downloading chrome-headless-shell: ${tenth * 10}%',
                );
              }
            }
            return chunk;
          })
          .pipe(into.openWrite());
    } finally {
      client.close();
    }
  }

  /// Marks this browser stopped for [reason] and ends its process.
  void _stop(String reason) {
    if (_stopped != null || _closing) return;
    _stopped = reason;
    _died.completeError(PageBrowserStopped(reason));
    _process.kill(ProcessSignal.sigkill);
  }

  /// Ends the process as a crash would, for tests.
  @visibleForTesting
  void crash() => _process.kill(ProcessSignal.sigkill);

  /// Stops the process without ending it, as a hang would, for tests.
  @visibleForTesting
  void freeze() => _process.kill(ProcessSignal.sigstop);

  /// [call], or [_NoAnswer] after [timeout], or [PageBrowserStopped] the
  /// moment the browser stops, whichever comes first. puppeteer fails a
  /// command on a closed connection but leaves an awaited event waiting
  /// forever, so nothing is awaited bare.
  Future<T> _bounded<T>(
    String what,
    Future<T> call, {
    Duration timeout = const Duration(seconds: 15),
  }) {
    if (_stopped case var reason?) {
      call.ignore();
      throw PageBrowserStopped(reason);
    }
    return Future.any<T>([call, _died.future])
        .timeout(timeout, onTimeout: () => throw _NoAnswer(what, timeout));
  }

  /// Whether the browser still answers a trivial command.
  Future<bool> _answers() async {
    try {
      await _bounded(
        'the browser',
        _browser.version,
        timeout: const Duration(seconds: 5),
      );
      return true;
    } on Object {
      return false;
    }
  }

  /// Photographs [url] at [viewport]: loaded, its fonts ready, then the whole
  /// page.
  ///
  /// Never throws and never waits without a deadline. A page that stalls
  /// fails alone; a browser that stopped fails this photograph and every one
  /// after it, each with [PageShot.browserStopped].
  Future<PageShot> capture(Uri url, PageViewport viewport) async {
    BrowserContext? context;
    var subscriptions = <StreamSubscription<Object?>>[];
    try {
      var opened = await _bounded(
        'opening a browser context',
        _browser.createIncognitoBrowserContext(),
      );
      context = opened;
      var page = await _bounded('opening a page', opened.newPage());
      var problems = <String>[];
      void problem(String line) {
        if (!problems.contains(line)) problems.add(line);
      }

      subscriptions = [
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
      await _bounded(
        'setting the viewport',
        page.setViewport(
          DeviceViewport(
            width: viewport.width,
            height: viewport.height,
            deviceScaleFactor: viewport.scale,
          ),
        ),
      );
      var response = await _bounded(
        'loading the page',
        page.goto(
          url.toString(),
          wait: Until.load,
          timeout: const Duration(seconds: 30),
        ),
        timeout: const Duration(seconds: 40),
      );
      if (!response.ok) {
        var said = await _bounded('reading its text', _bodyText(page));
        return PageShot(
          status: response.status,
          failure:
              'answered ${response.status}'
              '${said.isEmpty ? '' : ': ${_firstLine(said)}'}',
          problems: problems,
        );
      }
      await _bounded(
        'waiting for its fonts',
        page.evaluate<Object?>('() => document.fonts.ready.then(() => true)'),
      );
      var png = await _bounded(
        'the screenshot',
        page.screenshot(fullPage: true),
        timeout: const Duration(seconds: 30),
      );
      var texts = _lines(await _bounded('reading its text', _bodyText(page)));
      var tree = await _bounded(
        'reading its accessibility tree',
        page.accessibility.snapshot(),
      );
      return PageShot(
        status: response.status,
        png: png,
        texts: texts,
        tree: inspectNodeOfAx(tree),
        problems: problems,
      );
    } on PageBrowserStopped catch (e) {
      return _notPhotographed(e.reason);
    } on _NoAnswer catch (e) {
      // A page can stall alone. A browser that does not answer a trivial
      // command after it has stalled every page after this one too.
      if (await _answers()) {
        return PageShot(status: 0, failure: 'could not be photographed: $e');
      }
      _stop('it stopped answering ($e)');
      return _notPhotographed(_stopped!);
    } on Exception catch (e) {
      if (_stopped case var reason?) return _notPhotographed(reason);
      return PageShot(status: 0, failure: 'could not be loaded: $e');
    } finally {
      for (var subscription in subscriptions) {
        unawaited(subscription.cancel());
      }
      if (context != null && _stopped == null) {
        try {
          await _bounded(
            'closing its browser context',
            context.close(),
            timeout: const Duration(seconds: 10),
          );
        } on Object {
          // The next photograph asks again, and stops the browser if it is
          // gone.
        }
      }
    }
  }

  static PageShot _notPhotographed(String reason) => PageShot(
    status: 0,
    failure: 'not photographed: the browser stopped ($reason)',
    browserStopped: true,
  );

  Future<void> close() async {
    if (_stopped != null) return;
    _closing = true;
    try {
      await _browser.close().timeout(const Duration(seconds: 10));
    } on Object {
      _process.kill(ProcessSignal.sigkill);
    }
  }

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
