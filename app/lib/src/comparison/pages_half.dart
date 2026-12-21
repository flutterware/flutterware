import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:flutterware/comparison_report.dart';
import 'package:flutterware/plugins.dart';
// ignore: implementation_imports
import 'package:flutterware/src/inspect/node.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:pool/pool.dart';

import '../pages/page_browser.dart';
import '../pages/pages_index.dart';
import '../pages/pages_server.dart';
import 'cancel.dart';
import 'closure.dart';
import 'import_graph.dart';
import 'phase_clock.dart';
import 'runner.dart';
import 'shot_cache.dart';
import 'shot_key.dart';
import 'skip.dart';

/// One package's pages, as a comparison needs them.
class PagesPackageSpec {
  const PagesPackageSpec({
    required this.packagePath,
    required this.serve,
    this.inputs = const [],
    this.viewports = PageViewport.defaults,
  });

  /// Relative to a checkout root.
  final String packagePath;
  final StackRun serve;

  /// Relative to the package.
  final List<String> inputs;
  final List<PageViewport> viewports;

  static PagesPackageSpec? fromConfig(
    Map<String, Object?> config, {
    required String packagePath,
  }) {
    var serve = StackRun.fromJson(config['serve']);
    if (serve == null) return null;
    var viewports = [
      for (var raw in config['viewports'] as List? ?? const [])
        ?PageViewport.fromJson(raw),
    ];
    return PagesPackageSpec(
      packagePath: packagePath,
      serve: serve,
      inputs: [
        for (var input in config['inputs'] as List? ?? const [])
          if (input is String) input,
      ],
      viewports: viewports.isEmpty ? PageViewport.defaults : viewports,
    );
  }
}

/// The id of a sample at a viewport: `site/home@phone`.
String pageRowId(String sampleId, String viewport) => '$sampleId@$viewport';

/// Starts the browser the first time a half needs it, and keeps it for the
/// rest of the comparison.
class PageBrowserLease {
  PageBrowserLease({this.onProgress, this.clock});

  final void Function(String line)? onProgress;
  final PhaseClock? clock;

  Future<PageBrowser>? _browser;

  /// The running browser, or a new one when the last one stopped: a package
  /// whose browser crashed does not take the next package's with it.
  Future<PageBrowser> get browser async {
    if (_browser case var running?) {
      try {
        var started = await running;
        if (started.stopped == null) return started;
      } on Object {
        // It never started; start another.
      }
    }
    return _browser = () async {
      var watch = Stopwatch()..start();
      try {
        return await PageBrowser.launch(onProgress: onProgress);
      } finally {
        clock?.add('pages.browser', watch.elapsed);
      }
    }();
  }

  Future<void> close() async {
    var browser = _browser;
    _browser = null;
    if (browser == null) return;
    try {
      await (await browser).close();
    } on Object {
      // A browser that never started has nothing to close.
    }
  }
}

/// One package's pages, on both sides: skip when nothing they read changed,
/// otherwise serve both checkouts, photograph every sample at every viewport
/// and diff each pair.
class PagesRunner {
  PagesRunner({
    required this.spec,
    required this.headRoot,
    required this.baseRoot,
    required this.baseSha,
    required this.cache,
    required this.dart,
    this.baseDart,
    required this.browser,
    this.packageConfig,
    this.only,
    this.jobs = 1,
    this.clock,
    this.onItem,
    this.onProgress,
    this.cancel,
  });

  final PagesPackageSpec spec;
  final String headRoot;
  final String baseRoot;
  final String baseSha;
  final ShotCache cache;

  /// The dart a [ScriptRun] is run with.
  final String dart;

  /// The dart the base's [ScriptRun] is run with, when it is not [dart]: a
  /// base that pins another Flutter — see `ResolvedBase`.
  final String? baseDart;
  final PageBrowserLease browser;

  /// Relative path of the package config inside each checkout.
  final String? packageConfig;

  /// Compare only these sample or row ids.
  final List<String>? only;

  /// How many pages are photographed at once.
  final int jobs;
  final PhaseClock? clock;
  final void Function(ComparedItem item)? onItem;
  final void Function(String line)? onProgress;
  final CancelToken? cancel;

  String get _package => spec.packagePath;

  Future<ComparisonResult> run() async {
    var watch = Stopwatch()..start();
    var decision = clock == null
        ? _decide()
        : clock!.timeSync<_Decision>('pages.plan', _decide);
    if (decision.skip) {
      var items = [
        for (var row in decision.remembered)
          if (_wanted(row.id))
            ComparedItem(
              id: row.id,
              label: row.label,
              state: ComparedState.skipped,
            ),
      ];
      for (var item in items) {
        onItem?.call(item);
      }
      return ComparisonResult(
        items: items,
        baseSha: baseSha,
        headRoot: headRoot,
        elapsed: watch.elapsed,
        rendered: 0,
      );
    }

    PagesServer? head;
    PagesServer? base;
    try {
      onProgress?.call("pages: starting both checkouts' servers");
      var started = await Future.wait([
        _serve(headRoot, side: 'head'),
        _serve(baseRoot, side: 'base'),
      ]);
      head = started[0].server;
      base = started[1].server;
      var refusal = started[0].failure == null
          ? started[1].failure == null
                ? null
                : "the base checkout's pages command: ${started[1].failure}"
          : "this checkout's pages command: ${started[0].failure}";
      if (refusal != null) return _refused(refusal, watch.elapsed);

      PagesIndex headIndex;
      PagesIndex baseIndex;
      try {
        headIndex = head == null ? const PagesIndex([]) : await head.index();
      } on PagesServerFailed catch (e) {
        return _refused("this checkout's pages server: $e", watch.elapsed);
      }
      try {
        baseIndex = base == null ? const PagesIndex([]) : await base.index();
      } on PagesServerFailed catch (e) {
        return _refused("the base checkout's pages server: $e", watch.elapsed);
      }
      cancel?.check();
      if (decision.fingerprint case var fingerprint?) {
        _remember(fingerprint, headIndex);
      }
      return await _compare(
        head: head,
        base: base,
        headIndex: headIndex,
        baseIndex: baseIndex,
        because: decision.because,
        watch: watch,
      );
    } finally {
      for (var (server, whose) in [
        (head, "this checkout's"),
        (base, "the base checkout's"),
      ]) {
        if (server != null && !await server.stop()) {
          onProgress?.call(
            'pages: $whose pages command did not exit when its input closed, '
            'so it was killed',
          );
        }
      }
    }
  }

  ComparisonResult _refused(String note, Duration elapsed) => ComparisonResult(
    items: const [],
    baseSha: baseSha,
    headRoot: headRoot,
    elapsed: elapsed,
    rendered: 0,
    note: note,
  );

  bool _wanted(String rowId) {
    var only = this.only;
    if (only == null) return true;
    return only.contains(rowId) || only.contains(rowId.split('@').first);
  }

  /// The server for [root], or a null server when the base has no pages
  /// command at all: a branch that adds pages compares them against nothing.
  Future<({PagesServer? server, String? failure})> _serve(
    String root, {
    required String side,
  }) async {
    var directory = p.join(root, _package);
    var missing = !Directory(directory).existsSync()
        ? _package
        : switch (spec.serve) {
            ScriptRun(:var path)
                when !File(p.join(directory, path)).existsSync() =>
              p.normalize(p.join(_package, path)),
            _ => null,
          };
    if (missing != null) {
      return side == 'base'
          ? (server: null, failure: null)
          : (server: null, failure: '$missing does not exist');
    }
    var watch = Stopwatch()..start();
    try {
      var argv = await pagesArgv(
        spec.serve,
        dart: side == 'base' ? baseDart ?? dart : dart,
      );
      var server = await PagesServer.start(
        argv: argv,
        workingDirectory: directory,
      );
      return (server: server, failure: null);
    } on PagesServerFailed catch (e) {
      return (server: null, failure: '$e');
    } finally {
      clock?.add('pages.serve', watch.elapsed, side: side);
    }
  }

  Future<ComparisonResult> _compare({
    required PagesServer? head,
    required PagesServer? base,
    required PagesIndex headIndex,
    required PagesIndex baseIndex,
    required Map<String, int> because,
    required Stopwatch watch,
  }) async {
    var rows = _rows(baseIndex: baseIndex, headIndex: headIndex);
    var wanted = [
      for (var row in rows)
        if (_wanted(row.id)) row,
    ];
    var captures = <({_Row row, bool isBase})>[
      for (var row in wanted) ...[
        if (row.base != null && base != null) (row: row, isBase: true),
        if (row.head != null && head != null) (row: row, isBase: false),
      ],
    ];
    var shots = <String, _Filed>{};
    var done = 0;
    var pool = Pool(jobs < 1 ? 1 : jobs);
    var capturing = <String, Duration>{
      'base': Duration.zero,
      'head': Duration.zero,
    };
    PageBrowser? chrome;
    if (captures.isNotEmpty) chrome = await browser.browser;
    await Future.wait([
      for (var capture in captures)
        pool.withResource(() async {
          cancel?.check();
          var server = capture.isBase ? base! : head!;
          var sample = capture.isBase ? capture.row.base! : capture.row.head!;
          var side = capture.isBase ? 'base' : 'head';
          var started = Stopwatch()..start();
          var shot = await chrome!.capture(
            server.origin.resolve(sample.path),
            capture.row.viewport,
          );
          var filed = await _file(capture.row, sample, shot, side: side);
          capturing[side] = capturing[side]! + started.elapsed;
          shots['$side ${capture.row.id}'] = filed;
          done++;
          onProgress?.call('pages: photographed $done of ${captures.length}');
        }),
    ]);
    await pool.close();
    for (var MapEntry(:key, :value) in capturing.entries) {
      if (value > Duration.zero) clock?.add('pages.capture', value, side: key);
    }
    var lost = shots.values.where((filed) => filed.browserStopped).length;
    String? note;
    if (chrome?.stopped case var reason? when lost > 0) {
      note =
          'the browser stopped ($reason), so $lost of ${captures.length} '
          'photographs were not taken and their pages are not compared';
    }

    var comparing = PhaseTally();
    var items = <ComparedItem>[];
    for (var row in wanted) {
      var baseShot = shots['base ${row.id}'];
      var headShot = shots['head ${row.id}'];
      var keys = (
        base: baseShot?.key ?? _absent(row.id, 'base'),
        head: headShot?.key ?? _absent(row.id, 'head'),
      );
      ComparedItem item;
      if (row.base == null) {
        item = ComparedItem(
          id: row.id,
          label: row.label,
          state: ComparedState.added,
          note: headShot?.failure,
          shots: keys,
        );
      } else if (row.head == null) {
        item = ComparedItem(
          id: row.id,
          label: row.label,
          state: ComparedState.removed,
          note: baseShot?.failure,
          shots: keys,
        );
      } else {
        item = comparing.time<ComparedItem>(
          () => _diff(row, baseShot!, headShot!, keys),
        );
      }
      items.add(item);
      onItem?.call(item);
    }
    clock?.add('pages.compare', comparing.elapsed);
    items.sort((a, b) {
      var byState = a.state.index.compareTo(b.state.index);
      return byState != 0 ? byState : a.id.compareTo(b.id);
    });
    return ComparisonResult(
      items: items,
      baseSha: baseSha,
      headRoot: headRoot,
      elapsed: watch.elapsed,
      rendered: captures.length,
      because: because,
      note: note,
    );
  }

  ComparedItem _diff(
    _Row row,
    _Filed base,
    _Filed head,
    ({String base, String head}) keys,
  ) {
    // Not the page's doing, so neither `broke` nor `wasBroken`.
    if (base.browserStopped || head.browserStopped) {
      return ComparedItem(
        id: row.id,
        label: row.label,
        state: ComparedState.failed,
        note: head.browserStopped ? head.failure : base.failure,
        shots: keys,
      );
    }
    if (!base.rendered || !head.rendered) {
      return ComparedItem.of(
        id: row.id,
        label: row.label,
        baseRendered: base.rendered,
        headRendered: head.rendered,
        note:
            head.failure ??
            (base.failure == null ? null : 'on base: ${base.failure}'),
        shots: keys,
      );
    }
    var baseMeta = cache.meta(keys.base)!;
    var headMeta = cache.meta(keys.head)!;
    return ComparedItem.of(
      id: row.id,
      label: row.label,
      shots: keys,
      note: _problemsNote(base.problems, head.problems),
      pixels: PixelDiff.of(
        base: cache.read(keys.base)!,
        baseWidth: baseMeta.width,
        baseHeight: baseMeta.height,
        head: cache.read(keys.head)!,
        headWidth: headMeta.width,
        headHeight: headMeta.height,
      ),
      tree: TreeDiff.of(base.tree, head.tree),
      baseTexts: base.texts,
      headTexts: head.texts,
    );
  }

  /// The head's console errors and failed requests, or the base's said as
  /// the base's: the same problem on both sides is not this branch's doing.
  static String? _problemsNote(List<String> base, List<String> head) {
    String joined(List<String> lines) => lines.length <= 3
        ? lines.join('; ')
        : '${lines.take(3).join('; ')}; and ${lines.length - 3} more';
    if (const ListEquality<String>().equals(base, head)) return null;
    if (head.isNotEmpty) return joined(head);
    return 'on base: ${joined(base)}';
  }

  /// A key nothing is filed under: the side has no picture.
  String _absent(String rowId, String side) => ShotKey.of(
    kind: 'page',
    entryId: rowId,
    closure: 'absent-$side',
    sdk: 'chrome-$pagesChromeVersion',
  );

  Future<_Filed> _file(
    _Row row,
    PageSample sample,
    PageShot shot, {
    required String side,
  }) async {
    var texts = [
      ...shot.texts,
      if (sample.subject case var subject?) 'subject: $subject',
      if (sample.text case var text?)
        for (var line in const LineSplitter().convert(text))
          if (line.trim().isNotEmpty) 'text: ${line.trim()}',
    ];
    var png = shot.png;
    if (png == null) {
      return _Filed(
        key: null,
        failure: shot.failure ?? 'drew nothing',
        texts: texts,
        problems: shot.problems,
        browserStopped: shot.browserStopped,
      );
    }
    var treeJson = shot.tree?.toJson();
    var decoded = await Isolate.run(() => _decode(png));
    if (decoded == null) {
      return _Filed(
        key: null,
        failure: 'its screenshot could not be read',
        texts: texts,
        problems: shot.problems,
      );
    }
    var key = ShotKey.of(
      kind: 'page',
      entryId: row.id,
      closure: sha1.convert([
        ...png,
        ...utf8.encode(jsonEncode([texts, treeJson])),
      ]).toString(),
      sdk: 'chrome-$pagesChromeVersion',
    );
    if (!cache.has(key)) {
      cache.write(
        key,
        decoded.rgba,
        ShotRecord(
          format: 'raw',
          width: decoded.width,
          height: decoded.height,
          entryId: row.id,
        ),
      );
      if (treeJson != null) cache.writeTree(key, treeJson);
    }
    return _Filed(
      key: key,
      texts: texts,
      tree: shot.tree,
      problems: shot.problems,
    );
  }

  /// Every sample at every viewport, both sides, in the head's order.
  List<_Row> _rows({
    required PagesIndex baseIndex,
    required PagesIndex headIndex,
  }) {
    var bases = {for (var sample in baseIndex.samples) sample.id: sample};
    var heads = {for (var sample in headIndex.samples) sample.id: sample};
    var rows = <_Row>[];
    for (var id in {...heads.keys, ...bases.keys}) {
      var head = heads[id];
      var base = bases[id];
      var headViewports = head == null
          ? const <PageViewport>[]
          : head.viewports ?? spec.viewports;
      var baseViewports = base == null
          ? const <PageViewport>[]
          : base.viewports ?? spec.viewports;
      var names = {
        for (var viewport in headViewports) viewport.name: viewport,
        for (var viewport in baseViewports)
          if (!headViewports.any((v) => v.name == viewport.name))
            viewport.name: viewport,
      };
      for (var viewport in names.values) {
        var onHead = headViewports
            .where((v) => v.name == viewport.name)
            .firstOrNull;
        var onBase = baseViewports
            .where((v) => v.name == viewport.name)
            .firstOrNull;
        rows.add(
          _Row(
            id: pageRowId(id, viewport.name),
            label: '${(head ?? base)!.label} · ${viewport.name}',
            viewport: onHead ?? onBase!,
            head: onHead == null ? null : head,
            base: onBase == null ? null : base,
          ),
        );
      }
    }
    return rows;
  }

  /// Whether nothing [spec.serve] reads differs between the two checkouts.
  ///
  /// Only a [ScriptRun] can be answered: its imports are known. A command in
  /// any other language is always run.
  _Decision _decide() {
    var serve = spec.serve;
    if (serve is! ScriptRun) return const _Decision.run();
    var script = p.normalize(p.join(_package, serve.path));
    if (!File(p.join(baseRoot, script)).existsSync() ||
        !File(p.join(headRoot, script)).existsSync()) {
      return const _Decision.run();
    }
    var graph = ImportGraph.read(
      root: headRoot,
      packageConfig: p.join(
        headRoot,
        packageConfig ?? p.join('.dart_tool', 'package_config.json'),
      ),
    );
    var paths = <String>{
      ...graph.closureOf(script),
      p.join(_package, 'pubspec.yaml'),
      for (var input in spec.inputs)
        for (var root in [headRoot, baseRoot])
          ..._filesUnder(root, p.normalize(p.join(_package, input))),
    }.toList()..sort();
    var digests = DigestCache();
    var locks = LockSides(packagePath: _package, roots: [headRoot, baseRoot]);
    var lock = locks.forPackages(graph.packagesOf(script));
    var head = SourceClosure.of(
      paths,
      root: headRoot,
      digests: digests,
    ).merge(lock.inRoot(headRoot));
    var base = SourceClosure.of(
      paths,
      root: baseRoot,
      digests: digests,
    ).merge(lock.inRoot(baseRoot));
    if (head.fingerprint == base.fingerprint) {
      return _Decision.skip(head.fingerprint, _recall(head.fingerprint));
    }
    var changed = head.changedAgainst(base);
    return _Decision.run(
      fingerprint: head.fingerprint,
      because: foldReasons([
        switch (changed.length) {
          1 => '${changed.single} differs',
          var n => '$n files differ, including ${changed.first}',
        },
      ]),
    );
  }

  /// Every file at [path] in [root], relative to it: the file, or what a
  /// folder holds.
  static Iterable<String> _filesUnder(String root, String path) sync* {
    var absolute = p.join(root, path);
    if (File(absolute).existsSync()) {
      yield path;
      return;
    }
    var directory = Directory(absolute);
    if (!directory.existsSync()) {
      yield path;
      return;
    }
    for (var entity in directory.listSync(recursive: true)) {
      if (entity is! File) continue;
      if (p.basename(entity.path) == '.DS_Store') continue;
      yield p.relative(entity.path, from: root);
    }
  }

  /// The rows the last run of this package found, when its sources were
  /// [fingerprint]: what a skipped package lists as skipped.
  File _memoFor(String fingerprint) => File(
    p.join(
      cache.root,
      'pages',
      '${sha1.convert(utf8.encode('$_package\x00$fingerprint'))}.json',
    ),
  );

  List<({String id, String label})> _recall(String fingerprint) {
    var file = _memoFor(fingerprint);
    if (!file.existsSync()) return const [];
    try {
      var json = jsonDecode(file.readAsStringSync());
      return [
        for (var row in json as List)
          if (row case {'id': String id, 'label': String label})
            (id: id, label: label),
      ];
    } on Object {
      return const [];
    }
  }

  void _remember(String fingerprint, PagesIndex index) {
    var rows = _rows(baseIndex: const PagesIndex([]), headIndex: index);
    var file = _memoFor(fingerprint);
    try {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        jsonEncode([
          for (var row in rows) {'id': row.id, 'label': row.label},
        ]),
      );
    } on FileSystemException {
      // The memo only names skipped rows; a run without it is still whole.
    }
  }
}

class _Decision {
  const _Decision.run({this.fingerprint, this.because = const {}})
    : skip = false,
      remembered = const [];

  const _Decision.skip(String this.fingerprint, this.remembered)
    : skip = true,
      because = const {};

  final bool skip;
  final String? fingerprint;
  final Map<String, int> because;
  final List<({String id, String label})> remembered;
}

class _Row {
  _Row({
    required this.id,
    required this.label,
    required this.viewport,
    this.head,
    this.base,
  });

  final String id;
  final String label;
  final PageViewport viewport;
  final PageSample? head;
  final PageSample? base;
}

class _Filed {
  _Filed({
    required this.key,
    this.failure,
    this.texts = const [],
    this.tree,
    this.problems = const [],
    this.browserStopped = false,
  });

  final String? key;
  final String? failure;
  final List<String> texts;
  final InspectNode? tree;
  final List<String> problems;
  final bool browserStopped;

  bool get rendered => key != null;
}

({Uint8List rgba, int width, int height})? _decode(Uint8List png) {
  var image = img.decodePng(png);
  if (image == null) return null;
  if (image.numChannels != 4 || image.format != img.Format.uint8) {
    image = image.convert(numChannels: 4, format: img.Format.uint8);
  }
  return (
    rgba: image.getBytes(order: img.ChannelOrder.rgba),
    width: image.width,
    height: image.height,
  );
}
