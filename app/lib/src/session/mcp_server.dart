import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/server.dart';
import 'package:meta/meta.dart';
import 'package:dart_mcp/stdio.dart';
import 'package:flutterware/plugins.dart';

// ignore: implementation_imports
import 'package:flutterware/src/log_client.dart';
import 'package:path/path.dart' as p;

import '../changes/review_agent.dart';
import '../shell/repo_layout.dart';
import '../shell/worktree.dart';
import '../shell/worktree_discovery.dart';
import '../constants.dart';
import '../plugins/plugin_core.dart';
import '../utils/checkout_sdk.dart';
import '../utils/flutter_sdk.dart';
import 'action_shapes.generated.dart';
import 'job.dart';
import 'session.dart';

/// flutterware over MCP — the third renderer of the plugin contract.
///
/// It reimplements nothing. Every tool below opens a [Session] and reads the
/// same [PluginCore]s the GUI sidebar and `fw` read, which is what makes
/// "no renderer is privileged" true rather than aspirational.
///
/// A small fixed tool set, not one tool per action. The obvious mapping —
/// a tool per plugin action — puts every action of every plugin into an
/// agent's context on every request, and 8 plugins with 6 actions each is 50
/// tools to describe before answering a question about one. So discovery is a
/// tool (`flutterware_actions`) and invocation is a tool
/// (`flutterware_invoke`). Individual actions get promoted to their own tool
/// only when a good name beats a discovery round-trip — which exactly one
/// has: `flutterware_act`, the drive loop's hot path.
base class FlutterwareMcpServer extends MCPServer with ToolsSupport {
  FlutterwareMcpServer(
    super.channel, {
    Directory? workingDirectory,
    this.registry,
    this.openSession,
    this.flutterSdk,
  }) : workingDirectory = workingDirectory ?? Directory.current,
       super.fromStreamChannel(
         // The same constant `fw --version` prints. It was a literal here, and
         // this handshake was the only place a consumer could read the
         // version at all — which is the report that gave the CLI the command.
         implementation: Implementation(
           name: 'flutterware',
           version: flutterwareVersion,
         ),
         instructions:
             'Inspect and drive a Flutter project through its flutterware '
             'plugins. Start with flutterware_status; it loads and reports what '
             'every declared plugin knows. Anything that compiles, renders or '
             'spawns a process is an action — list them with '
             'flutterware_actions and run them with flutterware_invoke. '
             'To work on a *running* app, launch it with the run plugin and '
             'live in flutterware_act: edit, reload, act, observe. '
             'To **look at a widget** — how a control renders, whether a '
             'border survives its corner, which of two icons reads better, a '
             'state that is three clicks deep — do not build a harness for it: '
             '`previews screenshot` renders one entry to a PNG with the real '
             'fonts and the real theme, on any device in the table and at that '
             "device's pixel ratio. A widget test rendering to an image cannot "
             'answer the same question — it has no font loaded and draws every '
             'glyph as a box — and a shot of the whole app is too small to '
             'read. A widget that is not an entry yet becomes one in a few '
             'lines. '
             'Whatever you are looking at — a live app (flutterware_act), a '
             'preview (previews.inspect) or a step a scenario captured '
             '(scenarios.read) — the reply is the same **screen**: the things '
             'carrying words or responding to touch, nested under the layout, '
             'with their boxes and their state. And it takes the same '
             'questions: `find` for where something is, `at` for what is '
             'under a point, `styles` for the type ramp, `tree` for all of it '
             '(expensive), and `lens: act|look|design|raw` for how much to '
             'hand back at once. Learn it once; it is the same everywhere. '
             'One thing here is not a plugin: the human can leave notes on '
             'lines of the diff while you work. flutterware_status counts them '
             'and flutterware_review hands them over and takes your answers. '
             'Every call answers about one checkout of this repository: the '
             'one the client says your session works in, asked on every call, '
             'or else the one this server was started in. When a reply is '
             'about a checkout other than the one your session started in, or '
             'the server cannot tell, its first line says which. If that is '
             'not where you work, pass `worktree` with its name or path to '
             'flutterware_status, flutterware_actions, flutterware_invoke and '
             'flutterware_review.',
       ) {
    _registerChecked(_statusTool, _status);
    _registerChecked(_actionsTool, _actions);
    _registerChecked(_invokeTool, _invoke);
    _registerChecked(_actTool, _act);
    _registerChecked(_reviewTool, _review);
  }

  /// [registerTool], with the tool's own schema enforced on the way in.
  ///
  /// Because one level in already refuses, and the level above it did not.
  /// `Session` rejects an argument naming a parameter an action does not have,
  /// for the reason written at `_undeclared`: a dropped argument comes back as
  /// a well-formed answer to a question nobody asked, and nothing downstream
  /// can catch it. The wrapper keys — `plugin`, `action`, `arguments` — had no
  /// such rule, so `{"parameters": {...}}` instead of `{"arguments": {...}}`
  /// ran the action with its defaults and answered as if it had been asked.
  /// That is the same failure one level out, and it is worse there, because
  /// the strictness inside teaches a caller to expect to be told.
  ///
  /// `additionalProperties: false` on the schema is what does the refusing —
  /// `registerTool` validates against it, and so does any client holding the
  /// schema. This adds the sentence that flag cannot: which declared key was
  /// probably meant, and what the tool takes. "Additional property
  /// "parameters" is not allowed" says the call was wrong; "did you mean
  /// `arguments`?" says what to send instead, which is the difference between
  /// a retry and a round-trip through `listTools`.
  ///
  /// So the unknown-key check runs first and everything else — types, required
  /// keys — stays [Schema.validate]'s, unchanged and in its own words.
  void _registerChecked(
    Tool tool,
    FutureOr<CallToolResult> Function(CallToolRequest) handler,
  ) {
    registerTool(tool, validateArguments: false, (request) {
      var arguments = request.arguments ?? const <String, Object?>{};
      var refusal = _undeclaredArgument(tool, arguments);
      if (refusal != null) return _error(refusal);
      var errors = tool.inputSchema.validate(arguments);
      if (errors.isNotEmpty) {
        return CallToolResult(
          content: [
            for (var error in errors) Content.text(text: error.toErrorString()),
          ],
          isError: true,
        );
      }
      return handler(request);
    });
  }

  /// The refusal for the top-level keys the tool does not declare, or null.
  ///
  /// Only the outermost layer. `arguments` on `flutterware_invoke` is an open
  /// map by design — its keys are a plugin action's parameter ids, which this
  /// server cannot know and `Session` already checks.
  static String? _undeclaredArgument(Tool tool, Map<String, Object?>? given) {
    if (given == null || given.isEmpty) return null;
    var declared = (tool.inputSchema.properties ?? const {}).keys.toList();
    var undeclared = [
      for (var key in given.keys)
        if (!declared.contains(key)) key,
    ];
    if (undeclared.isEmpty) return null;
    return refuseUndeclared(tool.name, 'argument', undeclared, declared);
  }

  /// Every tool this server exposes, in the order it registers them.
  ///
  /// Public because the capability document is generated from it rather than
  /// from a hand-kept list — and `mcp_server_test` asserts a connected client
  /// sees exactly these, so the document cannot describe a surface that is not
  /// there.
  static List<Tool> get tools => [
    _statusTool,
    _actionsTool,
    _invokeTool,
    _actTool,
    _reviewTool,
  ];

  /// Where to resolve the project from, unless the call or the client's roots
  /// name another checkout of its repository. A session walks up to the repo
  /// root, so any directory inside the project works.
  ///
  /// It is also where the server was built from: `dart run flutterware mcp`
  /// resolved flutterware here, whichever checkout the client is working in.
  final Directory workingDirectory;

  /// The roots the client answered with most recently, or null before it has.
  ///
  /// A client spawns a project's servers wherever its config lives, which is
  /// not always where its session works: one running in a linked git worktree
  /// was measured starting them in the main checkout, and a server that took
  /// the project from its own directory then answered every call about a tree
  /// nobody was editing — while saying so only in a `root` field nobody reads.
  /// The roots say which checkout the client is working in.
  List<Root>? _lastRoots;

  /// The client's first answer: where its session was launched, which is
  /// what a reply about any other checkout is measured against.
  List<Root>? _launchRoots;

  /// The listing [_lastRoots] came from, so an answer that arrives after a
  /// newer one cannot overwrite it.
  var _listings = 0;
  var _answered = 0;

  /// Set once a listing has gone unanswered for [rootsTimeout]. A client
  /// that slow is not waited on again: calls take its last answer and ask
  /// again behind it, one listing at a time.
  var _rootsSlow = false;
  Future<void>? _backgroundListing;

  /// How long a call waits for the client to list its roots. A client
  /// answers in about a millisecond (measured), so this only bounds one that
  /// does not answer at all.
  @visibleForTesting
  static Duration rootsTimeout = const Duration(seconds: 5);

  @override
  void handleInitialized([InitializedNotification? notification]) {
    super.handleInitialized(notification);
    if (clientCapabilities.roots == null) return;
    // Listed now as well as on every call, so the launch directory is known
    // before the session has had a chance to move.
    unawaited(_listClientRoots());
    rootsListChanged?.listen((_) => unawaited(_listClientRoots()));
  }

  Future<List<Root>?> _listClientRoots() {
    var listing = ++_listings;
    return listRoots().then<List<Root>?>((result) {
      _launchRoots ??= result.roots;
      if (listing > _answered) {
        _answered = listing;
        _lastRoots = result.roots;
      }
      return result.roots;
    }, onError: (Object _) => null);
  }

  /// What the client lists as its roots now, or null when it cannot say.
  ///
  /// Asked on every call rather than cached until the client says they
  /// changed, because a client can move without saying so: a session that
  /// entered a git worktree mid-session was measured sending no
  /// `roots/list_changed`, and every call after it answered about the
  /// checkout it had left.
  Future<List<Root>?> _currentRoots() async {
    if (clientCapabilities.roots == null) return null;
    if (_rootsSlow) {
      _backgroundListing ??= _listClientRoots().whenComplete(
        () => _backgroundListing = null,
      );
      return _lastRoots;
    }
    var listing = _listClientRoots();
    try {
      return await listing.timeout(rootsTimeout) ?? _lastRoots;
    } on TimeoutException {
      _rootsSlow = true;
      _backgroundListing ??= listing.whenComplete(
        () => _backgroundListing = null,
      );
      return _lastRoots;
    }
  }

  /// Which checkout a call answers about, and the line its reply owes.
  ///
  /// The checkout [named] names when the call names one, else the one the
  /// client's roots name now, else the one the server was started in. The
  /// line says which it was whenever that is not the checkout the client's
  /// session was launched in, or when nothing says where that was: a `root`
  /// field in a reply is not where a reader looks for it.
  Future<({Directory directory, String? note})> _project(String? named) async {
    var roots = await _currentRoots();
    var start = _canonical(_startRoot);
    var worktrees = [
      for (var worktree in await WorktreeDiscovery().discover(start))
        Worktree(
          path: _canonical(worktree.path),
          gitName: worktree.gitName,
          branch: worktree.branch,
          head: worktree.head,
          isMain: worktree.isMain,
        ),
    ];
    var checkouts = [for (var worktree in worktrees) worktree.path];
    String? inRoots(List<Root>? roots) => roots == null
        ? null
        : checkoutIn(
            roots: _filePaths(roots),
            start: start,
            checkouts: checkouts,
          );
    var launched = inRoots(_launchRoots);
    bool isLaunched(String directory) =>
        launched != null && p.equals(_canonical(directory), launched);
    String describe(String directory) =>
        describeCheckout(_canonical(directory), worktrees: worktrees);

    if (named != null) {
      var directory = namedCheckout(named, start: start, worktrees: worktrees);
      if (directory == null) {
        throw SessionException(unknownCheckout(named, worktrees));
      }
      return (
        directory: Directory(directory),
        note: isLaunched(directory)
            ? null
            : 'Answered about ${describe(directory)}, as `worktree` asked.',
      );
    }

    var current = inRoots(roots);
    if (current == null) {
      return (
        directory: workingDirectory,
        note:
            'Answered about ${describe(workingDirectory.path)}, where this MCP '
            'server was started: the client named no checkout of this '
            'repository as where it works. If you work in another worktree, '
            'pass `worktree` with its name or path.',
      );
    }
    return (
      directory: Directory(current),
      note: isLaunched(current)
          ? null
          : 'Answered about ${describe(current)}, which the client names as '
                'where this session works now.'
                '${launched == null ? '' : ' It was launched in ${describe(launched)}.'}',
    );
  }

  static List<String> _filePaths(List<Root> roots) => [
    for (var root in roots)
      if (Uri.tryParse(root.uri) case var uri? when uri.isScheme('file'))
        _canonical(uri.toFilePath()),
  ];

  /// The directory a `worktree` argument names, or null when it names no
  /// checkout of [worktrees].
  ///
  /// A worktree's name (`~` for the main checkout) or its branch, which is
  /// how `flutterware_act` and an address name one, or the absolute path of
  /// a directory in it. Like a root, it lands at the same place in that
  /// checkout as [start] is in its own.
  ///
  /// A relative path is not taken as one. Resolved against anything, a typo
  /// would land inside some checkout and be answered about it.
  @visibleForTesting
  static String? namedCheckout(
    String named, {
    required String start,
    required List<Worktree> worktrees,
  }) {
    var checkouts = [for (var worktree in worktrees) worktree.path];
    var byName =
        worktrees.where((w) => w.name == named).firstOrNull ??
        worktrees.where((w) => w.branch == named).firstOrNull;
    String? path;
    if (byName != null) {
      path = byName.path;
    } else if (p.isAbsolute(named) && Directory(named).existsSync()) {
      path = _canonical(named);
    }
    if (path == null) return null;
    return checkoutIn(roots: [path], start: start, checkouts: checkouts);
  }

  /// The refusal for a `worktree` argument that names no checkout.
  @visibleForTesting
  static String unknownCheckout(String named, List<Worktree> worktrees) =>
      'No checkout of this repository is called "$named". Pass the name, the '
      'branch or the path of one of these: '
      '${[for (var worktree in worktrees) _listed(worktree)].join('; ')}.';

  static String _listed(Worktree worktree) => switch (worktree.branch) {
    var branch? => '${worktree.name} (branch $branch) at ${worktree.path}',
    null => '${worktree.name} at ${worktree.path}',
  };

  /// [directory] as a reply names it: the checkout holding it, with its
  /// branch.
  @visibleForTesting
  static String describeCheckout(
    String directory, {
    required List<Worktree> worktrees,
  }) {
    Worktree? holder;
    for (var worktree in worktrees) {
      if (!p.equals(worktree.path, directory) &&
          !p.isWithin(worktree.path, directory)) {
        continue;
      }
      if (holder == null || p.isWithin(holder.path, worktree.path)) {
        holder = worktree;
      }
    }
    if (holder == null) return directory;
    var branch = holder.branch;
    var at = p.equals(holder.path, directory)
        ? holder.path
        : '$directory in ${holder.path}';
    return branch == null
        ? 'the checkout at $at (detached)'
        : 'the checkout at $at (branch $branch)';
  }

  /// Where [start] sits in the first of [roots] that is one of [checkouts],
  /// or null when none is.
  ///
  /// [checkouts] are the worktrees of the repository [start] is in, so the
  /// answer is never another project: a client lists every directory its
  /// session may touch, and the server was started for this one. Among two
  /// checkouts of it the client's order decides — the measured client lists
  /// the directory its session works in first, and the protocol promises no
  /// order at all.
  ///
  /// A path belongs to the innermost checkout holding it. A client can make
  /// its worktrees inside the main checkout's directory, and git lists the
  /// main checkout first, so the first checkout holding a path would be the
  /// main one for every root.
  @visibleForTesting
  static String? checkoutIn({
    required List<String> roots,
    required String start,
    required List<String> checkouts,
  }) {
    String? checkoutOf(String path) {
      String? innermost;
      for (var checkout in checkouts) {
        if (!p.equals(checkout, path) && !p.isWithin(checkout, path)) continue;
        if (innermost == null || p.isWithin(innermost, checkout)) {
          innermost = checkout;
        }
      }
      return innermost;
    }

    var home = checkoutOf(start);
    if (home == null) return null;
    for (var root in roots) {
      if (checkoutOf(root) case var checkout?) {
        return p.normalize(p.join(checkout, p.relative(start, from: home)));
      }
    }
    return null;
  }

  /// [path] with its symlinks resolved, because git reports a worktree by its
  /// real path and a client may name it through a link.
  static String _canonical(String path) {
    try {
      return Directory(path).resolveSymbolicLinksSync();
    } on FileSystemException {
      return p.normalize(path);
    }
  }

  /// Which cores this server exposes. Null means the default set.
  final PluginCoreRegistry? registry;

  /// The SDK this server runs on, or null for the one that started it — see
  /// [FlutterSdkPath.findSdk]. A test names one it built.
  final FlutterSdkPath? flutterSdk;

  /// The SDK a call about [directory] runs on.
  ///
  /// The server runs on the SDK it was started with, for the checkout it was
  /// started in. A client can start it in the main checkout and then work in
  /// a worktree that pins another Flutter: launching an app there failed in
  /// pub (`The current Flutter SDK version is 3.52.0-0.1.pre. Because app
  /// requires Flutter SDK version 3.52.0-0.2.pre…`), and compiling its
  /// `tool/flutterware.dart` with an older Dart failed every call. So each
  /// call runs on what its checkout pins, as `fw` run there does — see
  /// [CheckoutSdk].
  ///
  /// Null when there is no SDK at all, which [Session.open] refuses in its
  /// own words.
  Future<CheckoutSdk?> _sdkFor(Directory directory) async {
    var running = flutterSdk ?? await FlutterSdkPath.findSdk();
    if (running == null) return null;
    return CheckoutSdk.of(
      findRepoRoot(directory.path) ?? directory.path,
      running: running,
      startedIn: _startRoot,
    );
  }

  /// How to get a session, when the caller has an opinion. Public for the same
  /// reason `FwCli` takes one: a test that drives both surfaces over the *same*
  /// session is what makes "the two agree" a checked claim rather than a hope.
  final Future<Session> Function()? openSession;

  /// Runs [body] on a session opened in the checkout the call is about.
  ///
  /// [request]'s `worktree` names that checkout on the tools that declare it
  /// for the purpose. `flutterware_act` declares one too, meaning which run to
  /// drive, so it passes [named] false and keeps that meaning.
  Future<CallToolResult> _withSession(
    CallToolRequest request,
    FutureOr<CallToolResult> Function(Session) body, {
    bool named = true,
  }) async {
    Session session;
    String? checkoutNote;
    String? sdkNote;
    try {
      if (openSession case var open?) {
        session = await open();
      } else {
        var project = await _project(
          named ? (request.arguments?['worktree'] as String?) : null,
        );
        checkoutNote = project.note;
        var sdk = await _sdkFor(project.directory);
        sdkNote = sdk?.problem(
          'This checkout',
          outcome: 'This answer ran on ${sdk.ranOn}.',
          then: 'and the next call runs on it',
        );
        session = await Session.open(
          project.directory,
          registry: registry,
          flutterSdk: sdk?.sdk,
          // Sessions log, and the default sink is stdout — which here is
          // the wire. A plugin that logs while loading would not be
          // noisy, it would be a corrupt frame, so the sink is part of
          // opening a session on this surface rather than something to
          // remember.
          logger: LogClient.writeTo(stderr),
          mcp: true,
        );
      }
    } on SessionException catch (e) {
      // A session that cannot open — no SDK above the running dart, no
      // project — used to escape here as an unshaped exception, which a
      // client renders as a protocol-level failure with the cause nowhere on
      // screen. It is an answer like any other: the message already says
      // what to fix.
      //
      // A checkout on the wrong SDK fails here most often, compiling its
      // `tool/flutterware.dart`, so the note on which SDK goes with it.
      var refusal = _error('$e');
      if (sdkNote != null) refusal = withNote(refusal, sdkNote, first: true);
      return checkoutNote == null
          ? refusal
          : withNote(refusal, checkoutNote, first: true);
    }
    try {
      var result = await body(session);
      if (sdkNote != null) result = withNote(result, sdkNote, first: true);
      // First, because it changes how everything after it reads.
      if (checkoutNote != null) {
        result = withNote(result, checkoutNote, first: true);
      }
      if (_staleResolutionNote(session.root) case var note?) {
        result = withNote(result, note);
      }
      return result;
    } finally {
      session.dispose();
    }
  }

  /// What flutterware resolved to when this process first answered.
  ///
  /// A server is `exec`'d once and then answers for the whole session out of
  /// the code it was compiled from, while the project underneath it can be
  /// upgraded, switched to a path dependency or rebased at any point. Nothing
  /// in a reply says which of the two a reader is looking at, and the two
  /// disagree in the worst possible way: a plugin the new revision defines is
  /// reported as *declared with no implementation*, which reads as "your
  /// `tool/flutterware.dart` is wrong" and sends the reader to the one file
  /// that is fine. The CLI in the same worktree answers correctly, because it
  /// is a fresh process — but only somebody who thinks to try both finds that
  /// out.
  ///
  /// Latched on the first call rather than at construction: a client connects
  /// while the bootstrap's `pub get` may still be settling, and the resolution
  /// that matters is the one the first answer was built from.
  ///
  /// Read from [workingDirectory], not from the project a call opens: that is
  /// where the server was built, and a client's root can be another checkout
  /// pinned to another flutterware.
  String? _flutterwareSeen;

  String get _startRoot =>
      findRepoRoot(workingDirectory.path) ?? workingDirectory.path;

  /// The line a reply owes when the project resolves a flutterware this
  /// process was not built from, or null.
  String? _staleResolutionNote(String root) {
    var resolved = resolvedFlutterware(root);
    if (resolved == null) return null;
    var seen = _flutterwareSeen ??= resolvedFlutterware(_startRoot) ?? resolved;
    return staleResolutionNote(
      seen: seen,
      resolved: resolved,
      startedIn: p.equals(_canonical(root), _canonical(_startRoot))
          ? null
          : _startRoot,
    );
  }

  /// Which Flutter [session] runs on: the version, or where it is when it
  /// records none. Beside `root`, because a worktree can pin another one
  /// than the checkout this server was started in.
  static String _flutterOf(Session session) {
    var sdk = session.workspace.flutterSdk;
    return sdk.version ?? sdk.root;
  }

  /// How many rows of any one list a status reply carries.
  ///
  /// Chosen against what the plugins actually show: it keeps every device, every
  /// surface of a splash, every icon role and every scenario whole, and cuts
  /// only the catalogs — dependencies, preview entries — which are what their
  /// own actions answer in full.
  static const _statusViewRows = 10;

  /// The `worktree` argument of every tool that answers about one checkout.
  ///
  /// Because the roots are the client's word, and a client that does not keep
  /// them current, or keeps none, leaves the agent as the only party that
  /// knows where its session works.
  static final _worktreeArgument = Schema.string(
    description:
        'Which checkout of this repository to answer about: a worktree name '
        '(`~` is the main checkout), its branch, or an absolute path inside '
        'it. Omitted, the checkout the client says this session works in, '
        'which it is asked on every call. Pass it to ask about another '
        'checkout, or when a reply opens by naming a checkout you do not '
        'work in. A name that is not a checkout is refused with the list of '
        'checkouts.',
  );

  static final _statusTool = Tool(
    name: 'flutterware_status',
    description:
        'What every declared flutterware plugin says about itself: status, '
        'sub-entries per package, and a text projection of the panel. Loads '
        'what has not been loaded yet, so the answer describes the project '
        'rather than what a previous call happened to warm. Loading is parsing '
        '— pubspecs, demo files — and never compiles, spawns a daemon or '
        'touches the network; that work lives behind flutterware_invoke. What '
        'each plugin can be *told to do* is flutterware_actions, not this. '
        'Two ways to ask for less: "brief" answers the status line per plugin '
        'without the panel — a fifth of the reply, and enough to see which '
        'plugin the question is about — and "plugin" answers that one in full.',
    inputSchema: Schema.object(
      properties: {
        'plugin': Schema.string(
          description:
              'One plugin, in full: its id or the last dotted segment — '
              '"flutterware.previews" or just "previews". Omitted, all of them.',
        ),
        'brief': Schema.bool(
          description:
              'Drop the panel projection, keeping the status line, the badge '
              'and the per-package entries. The projection is the inventory, '
              "and the inventory is what each plugin's own actions serve in "
              'full — measured at 90% of this reply.',
        ),
        'worktree': _worktreeArgument,
      },
      additionalProperties: false,
    ),
  );

  Future<CallToolResult> _status(CallToolRequest request) =>
      _withSession(request, (session) async {
        var brief = request.arguments?['brief'] == true;
        var only = request.arguments?['plugin'] as String?;
        // Named, so only that core is loaded — the rest is the work this call
        // was asked to skip.
        if (only != null) {
          PluginCore core;
          try {
            core = session.requireCore(only);
          } on SessionException catch (e) {
            return _error('$e');
          }
          await core.computeAll();
          return _json({
            'root': session.root,
            'worktree': session.worktree.branch ?? session.worktree.path,
            'flutter': _flutterOf(session),
            'review': reviewStatusJson(session.worktree.path),
            'plugins': [
              core.report.toJson(
                includeActions: false,
                includeView: !brief,
                viewRows: _statusViewRows,
              ),
            ],
          });
        }
        await computeAllCores(session.cores);
        return _json({
          'root': session.root,
          'worktree': session.worktree.branch ?? session.worktree.path,
          'flutter': _flutterOf(session),
          // **Notes are not a plugin, so nothing else here would mention
          // them.** A human can leave one on a line of the diff while the agent
          // works — that is what the feature is for — and before this line the
          // only way to find out was to be told. Three keys, on the call the
          // instructions say to start with.
          'review': reviewStatusJson(session.worktree.path),
          'plugins': [
            // Without the declarations, which is what the other tool is for.
            // Carrying them here made this call three quarters a duplicate of
            // flutterware_actions — 33k tokens of first contact on
            // flutterware's own repo, before a question had been asked.
            //
            // And with the long lists cut short for the same reason: what was
            // left was still 10k tokens, three quarters of it rows naming every
            // dependency of every package — a catalog this plugin has an
            // action for. The count of what was left out rides along, so a
            // reader that wants the rest knows there is a rest.
            for (var report in session.reports)
              report.toJson(
                includeActions: false,
                includeView: !brief,
                viewRows: _statusViewRows,
              ),
          ],
        });
      });

  /// The one tool here that is not about a plugin.
  ///
  /// A tool, because there is nowhere else to put it. Everything else on
  /// this server reaches a plugin core, and cores are resolved from the
  /// worktree's declared manifest — so a feature of the shell, available to
  /// every project whether or not it declares anything, has no action to be.
  /// Inventing an always-on pseudo-plugin for one feature is a larger change
  /// than the feature justifies.
  ///
  /// And a tool rather than a line in the docs, because the report this answers
  /// was an agent that *could* read the log — after deriving a sha1 of the
  /// worktree path from a commit message. A note written for a reader who has
  /// to reverse-engineer the storage to find it is a note that sits unread,
  /// which is exactly what happened.
  static final _reviewTool = Tool(
    name: 'flutterware_review',
    description:
        'Notes a human left on this checkout, and how you answer them. They '
        'are written on lines of the diff in the GUI while you keep working, '
        'so a note carries the code it was about rather than a line number '
        'that has since moved. Called with nothing, it hands back what is '
        'outstanding as markdown, each note headed by the id you answer it by; '
        '"all" includes what has already been dealt with. Resolve one when you '
        'have done what it asks — or when you disagree, and then the message '
        'is the whole point, because it is what the human sees beside their '
        'note. "unresolve" puts one back. Resolving is recorded as you, the '
        'agent, which is what makes it different from the human ticking it '
        'off. flutterware_status carries the outstanding count, so you can '
        'tell whether calling this is worth it.',
    inputSchema: Schema.object(
      properties: {
        'resolve': Schema.string(
          description:
              'The id of a note you have dealt with. Omitted, this call '
              'reads rather than writes.',
        ),
        'unresolve': Schema.string(
          description: 'The id of a note to put back on the outstanding list.',
        ),
        'message': Schema.string(
          description:
              'What to say beside the note — what you did, or why you did '
              'not. Goes with "resolve". Leave it out only for a note that '
              'needs no answer.',
        ),
        'all': Schema.bool(
          description:
              'Include the notes already resolved. Off by default: the '
              'outstanding ones are the work.',
        ),
        'worktree': _worktreeArgument,
      },
      additionalProperties: false,
    ),
  );

  Future<CallToolResult> _review(CallToolRequest request) =>
      _withSession(request, (session) async {
        var path = session.worktree.path;
        if (request.arguments?['resolve'] case String id) {
          return _json(
            reviewResolveJson(
              path,
              id,
              message: request.arguments?['message'] as String?,
            ),
          );
        }
        if (request.arguments?['unresolve'] case String id) {
          return _json(reviewResolveJson(path, id, resolve: false));
        }
        return _json(
          reviewListJson(
            path,
            worktree: session.worktree.branch ?? session.worktree.name,
            all: request.arguments?['all'] == true,
          ),
        );
      });

  static final _actionsTool = Tool(
    name: 'flutterware_actions',
    description:
        'Every action that can be invoked, per plugin. Call this before '
        'flutterware_invoke when you do not already know an action id. '
        'Without "plugin" it answers the index: every action of every plugin, '
        'with what it does and the names of the parameters it takes. Name a '
        'plugin to get that one in full — every parameter documented, and the '
        'shape of what comes back. Name an action too and it answers that one '
        'alone, which is the cheap ask when you already know what you are '
        'calling. In the full forms an action lists its parameters by key in '
        '"takes"; the keys are documented once each in the top-level '
        '"parameters", and "returns" names an entry in "types". Everything a '
        'key names is in the reply — a lookup never misses.',
    inputSchema: Schema.object(
      properties: {
        'plugin': Schema.string(
          description:
              'One plugin, in full: its id or the last dotted segment — '
              '"flutterware.previews" or just "previews". Omitted, the index.',
        ),
        'action': Schema.string(
          description:
              'One action of that plugin, alone — "act", "launch". Needs '
              '"plugin". Omitted, every action of the plugin.',
        ),
        'worktree': _worktreeArgument,
      },
      additionalProperties: false,
    ),
  );

  /// The index, or one plugin in full.
  ///
  /// Because the full answer does not fit. Every parameter of every action
  /// documented is 34k tokens on flutterware's own repo — past the 25k a client
  /// hands a model, so the reply an agent got was a note saying it had been
  /// written to a file. The one documented way to learn an action id could not
  /// be read. The index is a twentieth of that and carries what a call usually
  /// needs — the id, what it does, what it takes — and the plugin that turns out
  /// to matter is one more round trip away, in full.
  Future<CallToolResult> _actions(CallToolRequest request) => _withSession(
    request,
    (session) async {
      var requested = request.arguments?['plugin'] as String?;
      var wantedAction = request.arguments?['action'] as String?;
      if (requested == null && wantedAction != null) {
        return _error(
          'naming an action needs the plugin it belongs to — '
          '{"plugin": "run", "action": "$wantedAction"}. Without "plugin" this '
          'answers the index of every plugin.',
        );
      }
      if (requested == null) {
        return _json({
          'plugins': [
            for (var report in session.reports)
              {
                'id': report.id,
                'label': report.label,
                // A plugin with nothing to call says why — a build older than
                // the project's flutterware, usually.
                if (report.actions.isEmpty) 'description': ?report.description,
                'actions': [
                  for (var action in report.actions)
                    {
                      'id': action.id,
                      'description': ?action.description,
                      // Names only. Enough to call a parameterless action, or
                      // one whose parameters say what they are; anything else
                      // is what naming the plugin is for.
                      if (action.parameters.isNotEmpty)
                        'takes': [
                          for (var parameter in action.parameters) parameter.id,
                        ],
                    },
                ],
              },
          ],
        });
      }

      PluginCore core;
      try {
        core = session.requireCore(requested);
      } on SessionException catch (e) {
        return _error('$e');
      }
      var report = core.report;
      var actions = report.actions;
      if (wantedAction != null) {
        var one = actions.where((a) => a.id == wantedAction).toList();
        if (one.isEmpty) {
          return _error(
            '"$wantedAction" is not an action of ${report.id}. It has: '
            '${actions.map((a) => a.id).join(', ')}.',
          );
        }
        actions = one;
      }
      return _json({
        ..._describeActions(report.id, report.label, actions),
        if (core is MissingPluginCore) 'note': core.explanation,
      });
    },
  );

  /// One plugin's actions, with everything they share said once.
  ///
  /// The repetition was the size. Measured on `run` 2026-08-13: 93KB, of
  /// which `act`, `observe` and `navigate` were 45KB between them — three
  /// actions that take the same twenty-odd parameters and hand back the same
  /// `RunActResult`, spelled out three times. `RunControlResult` appeared four
  /// times. Nothing was wrong with any of it; it was just said over and over.
  ///
  /// So a parameter and a result shape are each documented once, in a table,
  /// and an action names them. A parameter id that means the *same* thing
  /// everywhere it appears is keyed by that id; one that differs between two
  /// actions is keyed `<action>.<id>`, so a key is never a claim that two
  /// different things are one. Every key in `takes` is in `parameters`, and
  /// every `returns` with a known shape is in `types` — a reader never has to
  /// guess whether a lookup will land.
  Map<String, Object?> _describeActions(
    String id,
    String label,
    List<PluginAction> actions,
  ) {
    // **The commonest spelling of an id wins the plain key; the odd ones out
    // get scoped.** Not "shared only if every action agrees" — that was the
    // first rule and it collapsed: `run` has sixteen actions taking `device`,
    // fifteen of them word for word and only `launch` saying something else,
    // and one disagreement scoped all sixteen. Majority-wins hoists the fifteen
    // and leaves `launch.device` standing on its own, which is the honest
    // reading of what is actually shared.
    //
    // Compared on the encoded form, because that is exactly what would have
    // been repeated.
    var spellings = <String, Map<String, int>>{};
    for (var action in actions) {
      for (var parameter in action.parameters) {
        var counts = spellings[parameter.id] ??= <String, int>{};
        var encoded = jsonEncode(parameter.toJson());
        counts[encoded] = (counts[encoded] ?? 0) + 1;
      }
    }
    // The winner per id, by count; ties broken by the encoding so two runs of
    // the same session never disagree about which one is `device`.
    var winner = {
      for (var entry in spellings.entries)
        entry.key:
            (entry.value.entries.toList()..sort((a, b) {
                  var byCount = b.value.compareTo(a.value);
                  return byCount != 0 ? byCount : a.key.compareTo(b.key);
                }))
                .first
                .key,
    };

    var parameters = <String, Object?>{};
    var takes = <String, List<String>>{};
    for (var action in actions) {
      var keys = <String>[];
      for (var parameter in action.parameters) {
        var encoded = jsonEncode(parameter.toJson());
        var key = encoded == winner[parameter.id]
            ? parameter.id
            : '${action.id}.${parameter.id}';
        keys.add(key);
        parameters[key] = parameter.toJson();
      }
      takes[action.id] = keys;
    }

    var types = <String, Object?>{};
    for (var action in actions) {
      if (action.returnsName case var name?) {
        // Read from generated data — the extraction ran at build time.
        if (resultShapes[name] case var shape?) types[name] = shape.toJson();
      }
    }

    return {
      'plugins': [
        {
          'id': id,
          'label': label,
          'actions': [
            for (var action in actions)
              {
                ...action.toJson()..remove('parameters'),
                if (takes[action.id] case var ids? when ids.isNotEmpty)
                  'takes': ids,
              },
          ],
        },
      ],
      if (parameters.isNotEmpty) 'parameters': parameters,
      if (types.isNotEmpty) 'types': types,
    };
  }

  static final _invokeTool = Tool(
    name: 'flutterware_invoke',
    description:
        'Run one plugin action. Argument keys are the parameter ids reported '
        'by flutterware_actions. Returns whatever the action produced — often '
        "a path to an artifact — with the plugin's status and a capped "
        'projection of its panel after the fact. A slow action narrates: ask '
        'for progress and what the panel is saying arrives as it changes — '
        'the entry being compiled, the point of a matrix, the launcher '
        'building an app.',
    inputSchema: Schema.object(
      properties: {
        'plugin': Schema.string(
          description:
              'Plugin id, or its last dotted segment: "flutterware.scenarios" or '
              'just "scenarios".',
        ),
        'action': Schema.string(description: 'Action id.'),
        'arguments': Schema.object(
          description: 'Action arguments, keyed by parameter id.',
        ),
        'brief': Schema.bool(
          description:
              'Drop the panel projection from the reply, keeping the status '
              'line and the per-package entries. The projection is the '
              "plugin's inventory, which is the same catalog its own actions "
              'serve in full and does not change because an action ran — on a '
              '127-scenario suite it was twice the answer it rode on.',
        ),
        'worktree': _worktreeArgument,
      },
      required: ['plugin', 'action'],
      additionalProperties: false,
    ),
  );

  Future<CallToolResult> _invoke(
    CallToolRequest request,
  ) => _withSession(request, (session) async {
    var pluginName = request.arguments?['plugin'] as String?;
    var actionId = request.arguments?['action'] as String?;
    if (pluginName == null || actionId == null) {
      return _error('Both "plugin" and "action" are required.');
    }

    var arguments =
        (request.arguments?['arguments'] as Map?)?.cast<String, Object?>() ??
        const <String, Object?>{};
    var brief = request.arguments?['brief'] == true;

    PluginCore core;
    try {
      // Resolved before the job rather than from it, so progress can be
      // followed from before the first line: `invoke` starts the action
      // running, and a plugin that says something in its first synchronous
      // step would have said it into an empty room.
      core = session.requireCore(pluginName);
    } on SessionException catch (e) {
      // The message names what *is* declared, so a model that guessed wrong
      // can correct itself without a second round-trip.
      return _error('$e');
    }

    // The report attached below is a pure read of cached state — and this
    // session is seconds old, built for this one call, so without a load
    // first that read is of a core that has seen nothing. That is how a
    // `logs` action came back carrying 200 real lines beside a report saying
    // `Checked: never`: the result was the action's, the report was the
    // fresh core's. Loaded before the job rather than after it, so the
    // action's own updates land on top.
    await core.computeAll();
    var stopFollowing = _followProgress(core, request.meta?.progressToken);
    var job = session.invoke(pluginName, actionId, arguments: arguments);
    var result = await job.done;
    stopFollowing();
    if (!result.ok) return _error(describeJobError(result.error!));

    var artifact = result.artifacts.isEmpty ? null : result.artifacts.first;
    var summary = {
      'plugin': job.plugin,
      'action': job.action,
      'result': switch (result.value) {
        PluginResult data => data.toJson(),
        var other => other,
      },
      // The report after the fact, so an agent sees what changed without
      // a second round-trip.
      //
      // **Its status, its children and its view — not its declarations.** What
      // changed is the first three; the fourth is the same static list the
      // caller read once from flutterware_actions, and repeating it made a
      // screenshot's reply 94% boilerplate. An agent iterating on a widget
      // calls this every edit, so that was the cost paid most often here: ~6.9k
      // tokens per call on the sample project, ~9.8k on flutterware's own repo.
      //
      // The view is capped for the same reason and by the same rule the status
      // tool uses, because most of it is the *inventory* — which did not
      // change either, and whose rows are the expensive kind: each carries a
      // `fw://` address the result beside it does not. `scenarios run` with
      // `steps: none` on a 63-scenario suite came back 50KB and blew the MCP
      // result limit with an 18KB result under a 34KB re-listing of scenarios
      // nobody had asked to see. The leaner the answer asked for, the larger
      // the projection's share of it — which is exactly backwards.
      'report': core.report.toJson(
        includeActions: false,
        includeView: !brief,
        viewRows: _statusViewRows,
      ),
    };

    return _jsonWithImage(session, artifact, summary);
  });

  /// Forwards what the plugin is saying about itself while the job runs, and
  /// returns the way to stop.
  ///
  /// The line the panel is showing, and nothing invented. A core moves its
  /// report's status as it works — `building`, `2 of 40 · 3 broken`, `Syncing
  /// files to device macOS` — because that is what the sidebar renders, and
  /// [PluginCore.changes] is the same bump every renderer already subscribes
  /// to. So an agent watching a three-minute action reads what a human beside
  /// it would read, out of one source. A plugin that reports nothing while it
  /// works sends nothing: silence is accurate, and a heartbeat that only means
  /// "still alive" is what a timeout is for.
  ///
  /// Only when the client asked. The token is the opt-in the protocol defines
  /// — no token, no traffic — and the notifications never extend a client's
  /// timeout, so this adds visibility rather than patience.
  void Function() _followProgress(PluginCore core, ProgressToken? token) {
    if (token == null) return () {};
    var sent = 0;
    // Seeded with what the plugin is already saying, because this subscribes
    // before the action starts: a device count from before the call, or a
    // failure from this morning's build, is not progress. What the action says
    // next is.
    var said = _progressLines(core);
    var subscription = core.changes.stream.listen((_) {
      // The bump carries no payload, so most of them are about something else
      // entirely — a report is one object and any part of it moving rings this
      // bell. Only a changed line is progress.
      for (var line in _progressLines(core).entries) {
        if (said[line.key] == line.value) continue;
        said[line.key] = line.value;
        notifyProgress(
          ProgressNotification(
            progressToken: token,
            // Monotonic and unitless: the protocol asks progress to increase
            // and takes `total` as optional. A count of things said is the only
            // honest number here — an action that knows its own denominator
            // says so in its message.
            progress: ++sent,
            message: line.value,
          ),
        );
      }
    });
    return () => unawaited(subscription.cancel());
  }

  /// What the plugin is saying right now, keyed by who is saying it.
  ///
  /// The plugin *and* its children, because which one carries the news depends
  /// on the plugin: previews moves its own line while it audits, and a run
  /// moves the row of the app being built — `Studio (dev) · macOS: Syncing
  /// files to device macOS…` — while its own line goes on counting devices.
  /// Keying by speaker is what lets both be followed without either drowning
  /// the other in repeats.
  static Map<String, String> _progressLines(PluginCore core) {
    var report = core.report;
    return {
      if (!report.status.isEmpty) '': report.status.message,
      for (var child in report.children)
        if (!child.status.isEmpty)
          child.id: '${child.label}: ${child.status.message}',
    };
  }

  /// One drive transaction, promoted to its own tool.
  ///
  /// The gui-cli-mcp architecture reserved promotion for "the drive loop,
  /// decided with a real client in front of us" — this is that loop. An agent
  /// iterating on a live app calls this every step; making it ride
  /// flutterware_invoke would cost a discovery round-trip to learn the one
  /// action the whole session is made of.
  static final _actTool = Tool(
    name: 'flutterware_act',
    description:
        'One transaction against the running app — the loop tool for live '
        'work: edit code, hot-reload (flutterware_invoke run.reload), then '
        'act or observe here. Every reply is one settled moment of the app: '
        'screenshot, visible texts, what it printed since the last step, and '
        'what the human tapped since the last step (`human`) — nothing to '
        'correlate. Targets resolve inside the app at act time, '
        'retry through route transitions, and are refused loudly with the '
        'screen they were refused on; a silent wrong-target tap cannot '
        'happen. `settled` is about painting, not about loading: false means '
        'the budget ran out with the app still animating (normal for a '
        'spinner, act anyway), and true means nothing is animating — a '
        'pending fetch schedules no frame, so a screen still reading '
        '"Loading…" reports settled: true and wants another wait. Needs an '
        'app '
        'launched by flutterware (run.launch). Every step is archived whole '
        "— picture, tree, semantics, texts and a manifest — under the reply's "
        "`capture`, and the reply's `journal` is the JSON-lines index of all "
        'of them with absolute paths, so a client that can read files can go '
        'back to any step without asking. Read the `.png` and the '
        '`.capture.json` that way; do not read a `.tree.json`, which is ~120KB '
        'of raw nodes — that is what screen/find/at/styles exist to spare you. '
        "The GUI's Steps tab renders the same journal. On a phone, keep "
        'the app in the foreground: iOS suspends a backgrounded app and it '
        'answers nothing until somebody brings it back — you get a timeout '
        'saying exactly that, and `{"verb": "foreground", "layer": '
        '"native"}` is how you fix it yourself. A hidden desktop window and '
        'a backgrounded Android app both drive fine. When a target is '
        'refused for something you can see in the screenshot but not in the '
        "texts — a permission dialog, a webview's contents — retry it with "
        'layer: native. For flows '
        'expressible headlessly, scenarios are milliseconds and '
        'deterministic — reach for this tool when it must be the real '
        'thing: real backend, real data, real device, or the flutterware '
        'GUI itself.',
    inputSchema: Schema.object(
      properties: {
        'verb': Schema.string(
          description:
              'tap | doubleTap | longPress | secondaryTap | hover | unhover '
              '| drag | scroll | scrollTo | enterText | key | back | wait | '
              'observe | navigate. observe is the act-less transaction — the '
              'opening move, and the call after a reload. doubleTap taps '
              'twice with a real gap between (a recognizer reads two taps '
              'closer than 40ms as one), and secondaryTap right-clicks, which '
              'is how a context menu is asked for. The mouse-and-keyboard '
              'verbs are what a desktop app needs and a phone does not. hover '
              'parks a mouse '
              'over a target and holds it there, which is how a tooltip, a '
              'hover tint or a control that only appears to a mouse gets onto '
              'the screen at all — the tooltip lands in `texts` like any '
              'other widget; the pointer stays put until unhover moves it, '
              'exactly as a real mouse would. scroll turns the wheel over a '
              'target, and a wheel is hit-tested, so it scrolls *that* pane — '
              'scrollTo picks a scrollable and walks it, which is the other '
              'question. key presses a chord (`keys`), and needs the app to '
              'hold focus: a keystroke dispatches from the focused widget '
              'upwards, so with nothing focused it misses every Shortcuts '
              'binding — tap or enterText something first, and a key that '
              'went nowhere says so rather than reporting success. It is for '
              'shortcuts and navigation, never for typing: enterText is the '
              'verb that types. On '
              'layer: native: observe | tap | enterText | foreground.',
        ),
        'layer': Schema.string(
          description:
              "Which tree to address. Omit for the app's own widget tree — "
              'fast, exact, and where everything Flutter draws lives. '
              '"native" addresses the platform\'s accessibility tree '
              'instead: slower (Android ~4s a step, iOS simulator ~0.6s) but '
              'it sees what Flutter cannot — permission dialogs and other '
              'native popups, the contents of a webview or map, another app '
              'the flow jumped to — and its screenshot is the real device '
              'screen rather than a raster of the Flutter layer. Two limits '
              'worth knowing: on Android the tree is the focused window, so '
              'a dialog is fully there but the soft keyboard is not; on '
              'macOS it is for native chrome, because a Flutter app usually '
              'publishes none of its own widgets to macOS accessibility — '
              'some processes do, and then you simply see more. '
              'Use verb: foreground here to bring back a suspended iOS app '
              '— or a simulator with no window, which it opens first.',
        ),
        'target': Schema.string(
          description:
              'Bare text matches a visible string. JSON names the rest: '
              '{"key": …}, {"label": …}, {"tooltip": …}, {"containing": …}, '
              '{"within": {"scope": …, "child": …}}, '
              '{"nth": {"target": …, "index": …}}, {"at": {"x": …, "y": …}}. '
              'A reply text ending in … was truncated — target it with '
              '{"containing": <prefix>}, not the truncated string. {"at"} is '
              'a hit test at that point, in the same logical pixels every box '
              'in this reply uses: it takes the innermost widget under it and '
              'then puts the finger down on the point itself rather than on '
              "that widget's centre — which is how a canvas is driven at all: "
              'an SVG map, a chart, a signature pad, anything whose zones are '
              'painted rather than laid out, where every zone shares one '
              'widget and one box. On layer: native the same grammar '
              'minus key/tooltip/within, plus {"role": …}, and there {"at"} '
              'is a screen coordinate — divide a point read off that '
              "screenshot by the reply's screenshotScale first.",
        ),
        'text': Schema.string(
          description: 'What enterText types, as one editing value.',
        ),
        'route': Schema.string(
          description:
              'For navigate — needs the app to have registered a '
              'navigation handler.',
        ),
        'dx': Schema.num(
          description: 'For drag and scroll: horizontal distance, logical px.',
        ),
        'dy': Schema.num(
          description:
              'Vertical distance, and the sign depends on the verb: drag is a '
              'finger, so negative moves it up the screen; scroll is a wheel, '
              'whose delta is added to the scroll offset, so positive moves '
              "*down* the list. Opposite conventions, both the platform's.",
        ),
        'gapMs': Schema.int(
          description:
              'For doubleTap: real milliseconds between the two taps. 80 by '
              'default, the middle of the only window that works — under 40 '
              'the recognizer reads them as one restarted tap, over 300 as '
              'two separate ones.',
        ),
        'keys': Schema.string(
          description:
              'For key: the chord to press. `+`-separated, the last name '
              'fires and the ones before it are held for it — `escape`, '
              '`enter`, `meta+k`, `shift+tab`. This is for shortcuts and '
              'navigation, not for typing: a character never reaches a text '
              'field through a key event on any platform, so `a` leaves a '
              'focused field empty — enterText is the verb that types. Names '
              'are LogicalKeyboardKey '
              'debug names spelled any way that reads (`arrowDown`), a single '
              'character (`k`), or a shorthand (`cmd`, `ctrl`, `alt`, `opt`, '
              '`shift`, `esc`). A Mac shortcut and its Windows/Linux twin are '
              'different chords: meta+k, control+k.',
        ),
        'waitMs': Schema.int(description: 'For wait: real milliseconds.'),
        'holdMs': Schema.int(
          description:
              'For hover and unhover: how long to keep the pointer there '
              'before settling, in real milliseconds. 600 by default, and cut '
              'short the moment the app reacts — a settle waits on frames, '
              'and what a hover is usually asked about is a timer (a '
              "tooltip's waitDuration), which schedules no frame until it "
              'fires. 0 skips the hold, for a plain enter/exit check.',
        ),
        'settleMs': Schema.int(
          description:
              'Settle budget, default 800. Running out is reported, never an '
              'error. It waits on frames, tickers and image decodes — a '
              'pending fetch is invisible to it, so raising this does not '
              'make a loading screen finish; `wait` and observe again does.',
        ),
        'lens': Schema.string(
          description:
              'How much to hand back, as one word, for this call: "act" (the '
              'screen alone — the default, and what nearly every step wants), '
              '"look" (+ the picture), "design" (+ every text style on the '
              'screen), "raw" (+ the whole widget tree, ~20,000 tokens). Any '
              'flag you name explicitly beats it. To keep one shape for a '
              'stretch of work, pin it once with the run plugin\u2019s `lens` '
              'action instead of repeating it — replies say which lens shaped '
              'them, and mark a pinned one.',
        ),
        'item': Schema.int(
          description:
              "Act on the numbered thing from the last reply's screen, "
              'instead of naming a target. The way past "2 widgets match", '
              'and the only way to reach a control with no words. Resolved to '
              "that item's box centre and then through the usual ladder, so "
              'covered or gone is still refused — and the finger lands on '
              'that coordinate, so it is the box you were shown that gets '
              'pressed. Numbers are per observation.',
        ),
        'screen': Schema.bool(
          description:
              'What is on the screen and what can be done to it — every '
              'control and every text, with its words, its box and whether '
              'it is the current one of its group, nested under the panes '
              'and lists that hold them. On by default, and the thing to '
              'read first: a twentieth of the tree, and it answers more, '
              'because a tree cannot say which control is disabled or which '
              'tab is selected. Pass false when you only want the picture.',
        ),
        'find': Schema.string(
          description:
              'Report only nodes whose type, description or accessibility '
              'label contains this — "ElevatedButton", "Save". The cheap way '
              "to a widget's colour, size and source, and how to get a node "
              'id without reading a tree first.',
        ),
        'at': Schema.string(
          description:
              'Report the chain of widgets under this point, as "x,y" in '
              'logical pixels — the same space every box in this reply uses, '
              'so a box centre from `screen` needs no translation. Outermost '
              'first, capped at the innermost eight. Where the layout answers '
              'are: the Row three levels out is what has the alignment.',
        ),
        'styles': Schema.bool(
          description:
              'Every distinct size/weight/colour of text on screen, most-used '
              'first, with a sample each — the type ramp and the palette as '
              'one small table. What to ask instead of reading a tree when '
              'the question is "are these two greys the same grey".',
        ),
        'tree': Schema.bool(
          description:
              'Include the widget tree inline. Off by default and the '
              'heaviest thing in a reply by an order of magnitude — `screen` '
              'says what is there, and find/at/styles answer most of what a '
              'whole tree gets read for. Scope it with treeRoot, treeDepth '
              'and treeNoise.',
        ),
        'treeRoot': Schema.string(
          description:
              'Report this node and everything under it instead of the whole '
              'tree — a node id from an earlier read of the same screen, like '
              '"0/3/1/0". An id names a position, so one from a screen that '
              'has changed is refused rather than guessed at.',
        ),
        'treeDepth': Schema.int(
          description:
              'How many levels below the reported root to include, counted '
              'after the noise filter. A node whose children were cut says '
              'how many with `elided`, so a bounded read is never mistaken '
              'for a complete one.',
        ),
        'treeNoise': Schema.bool(
          description:
              "Default true: drop widgets that share their only child's box "
              '— MouseRegion, GestureDetector, Gap, Expanded and the rest of '
              'the wrappers — keeping whichever of the two carries the words, '
              'the flex or the properties. Ids never move, so a surviving '
              'child can sit directly under a node that is not its parent. '
              'Pass false when the question is about the wrappers themselves.',
        ),
        'screenshot': Schema.bool(
          description:
              'Return the picture, not just archive it. Every step is '
              'photographed either way and the frame is on disk under the '
              "reply's `capture` — this decides whether it enters your "
              'context, at ~810 tokens. Off by default: `screen` answers most '
              'of what a picture used to be read for. Ask for it when the '
              'question is how something *looks*; it attaches itself when a '
              'step is refused or the app throws.',
        ),
        'maxSide': Schema.int(
          description:
              "Cap the screenshot's longest side in pixels. 900 by default.",
        ),
        'device': Schema.string(
          description: 'Which device, when more than one app is running.',
        ),
        'entrypoint': Schema.string(
          description: 'Which entry point, when a device runs more than one.',
        ),
        'worktree': Schema.string(
          description:
              'Worktree name or path, to drive a run another checkout '
              'launched. Only runs from this worktree match when omitted — '
              'the refusals name the worktrees that have one.',
        ),
        'run': Schema.string(
          description:
              'The run key, when nothing else separates two runs — two '
              'Studios on one device from one worktree. The ambiguity refusal '
              'lists the keys; `apps` reports them too.',
        ),
      },
      required: ['verb'],
      additionalProperties: false,
    ),
  );

  /// Every property `_actTool` advertises, and nothing else. The schema and
  /// this list drift independently — an argument declared but not forwarded
  /// is silently dropped, and the refusal that told the agent to pass it
  /// becomes a dead end — so a test asserts they stay equal.
  static const actArguments = [
    'verb',
    'layer',
    'target',
    'item',
    'lens',
    'text',
    'route',
    'dx',
    'dy',
    'keys',
    'gapMs',
    'waitMs',
    'holdMs',
    'settleMs',
    'screen',
    'find',
    'at',
    'styles',
    'tree',
    'treeRoot',
    'treeDepth',
    'treeNoise',
    'screenshot',
    'maxSide',
    'device',
    'entrypoint',
    'worktree',
    'run',
  ];

  Future<CallToolResult> _act(CallToolRequest request) =>
      _withSession(request, named: false, (session) async {
        var arguments = <String, Object?>{
          for (var key in actArguments) key: ?request.arguments?[key],
        };

        Job job;
        try {
          job = session.invoke('run', 'act', arguments: arguments);
        } on SessionException catch (e) {
          return _error('$e');
        }
        var result = await job.done;
        if (!result.ok) return _error(describeJobError(result.error!));

        // Lean on purpose: no report attach. This is the call an agent makes
        // most; the act result is the whole story of the step.
        var summary = {
          'result': switch (result.value) {
            PluginResult data => data.toJson(),
            var other => other,
          },
        };
        var artifact = result.artifacts.isEmpty ? null : result.artifacts.first;
        return _jsonWithImage(session, artifact, summary);
      });

  /// An image artifact comes back as an image, not as a path. An agent
  /// asked to screenshot something wants to *see* it, and a path it cannot
  /// open is the difference between a working tool and a plausible one. The
  /// JSON travels alongside, so the address and the resolved axes are still
  /// there to ask for the same frame again.
  ///
  /// **A picture that names its `pages` is sent as those instead.** A model
  /// is shown an image no taller than about two thousand pixels, so a
  /// phone's whole list in one picture arrives about a hundred and fifty
  /// pixels wide — sent, and unreadable. The pages are the same picture a
  /// screen at a time, and the whole one is still at `path` for anything
  /// that is not a model.
  static CallToolResult _jsonWithImage(
    Session session,
    Artifact? artifact,
    Map<String, Object?> summary,
  ) {
    var images = imagesOf(artifact, root: session.root);
    if (images.isEmpty) return _json(summary);
    return CallToolResult(
      content: [
        ...images,
        TextContent(text: _encode(summary)),
      ],
    );
  }

  /// The images [artifact] is shown as, read from under [root]: its pages
  /// when it names them, itself otherwise, and nothing when it is not a
  /// picture or its files are gone.
  @visibleForTesting
  static List<ImageContent> imagesOf(
    Artifact? artifact, {
    required String root,
  }) {
    if (artifact == null || !artifact.kind.startsWith('image/')) {
      return const [];
    }
    var paths = switch (artifact.meta['pages']) {
      List pages when pages.isNotEmpty => [for (var page in pages) '$page'],
      _ => [?artifact.path],
    };
    return [
      for (var path in paths)
        if (File(p.join(root, path)) case var file when file.existsSync())
          ImageContent(
            data: base64Encode(file.readAsBytesSync()),
            mimeType: artifact.kind,
          ),
    ];
  }

  /// Compact, unlike the CLI's `--json`.
  ///
  /// The reader here is a model, and indentation is the one thing on this wire
  /// that no reader benefits from: it was 47% of a `flutterware_actions` reply
  /// and 39% of a status. `fw --json` keeps its indentation — that one is read
  /// by a person and piped into `jq`.
  static String _encode(Object? value) => jsonEncode(value);

  static CallToolResult _json(Object? value) =>
      CallToolResult(content: [TextContent(text: _encode(value))]);

  /// The project's own resolution file, or null where it has none.
  ///
  /// [root] is a git worktree with a `tool/flutterware.dart` in it, which is
  /// not always a Dart package: a repo may keep its app in a subdirectory and
  /// its config at the top, and `discoverPackages` supports exactly that. So
  /// the root is tried first — a workspace writes one `package_config.json`
  /// there and none in its members — and the declared packages after it.
  /// Looking only at the root would have made this whole check a silent no-op
  /// in the layouts least likely to notice.
  static File? packageConfigOf(String root) {
    var atRoot = File(p.join(root, '.dart_tool', 'package_config.json'));
    // Answered before the scan, not inside it: this runs on every tool call,
    // and the root holds the resolution in every layout but one.
    if (atRoot.existsSync()) return atRoot;
    for (var package in discoverPackages(root)) {
      var file = File(
        p.join(root, package, '.dart_tool', 'package_config.json'),
      );
      if (file.existsSync()) return file;
    }
    return null;
  }

  /// What the project resolves flutterware to, or null where nothing can be
  /// read — the resolved locations of `flutterware` and `flutterware_app`,
  /// which is what changes when the code behind a plugin id changes.
  ///
  /// The identity and not the file's timestamp. A timestamp answers "has
  /// anything been resolved", which is a different and much commoner event:
  /// an IDE runs `pub get` when a pubspec is saved, a rebase moves one, an
  /// unrelated dependency is added — and none of those make this server stale.
  /// A `rootUri` carries the version for a hosted dependency and the commit
  /// for a git one, so it moves when, and only when, the answer would differ.
  ///
  /// It cannot see a **path** dependency whose source was edited in place:
  /// nothing in the resolution moves, and the running process is the only
  /// thing that is out of date. That is the checkout-on-itself case, where
  /// a rebuild is the loop anyway.
  static String? resolvedFlutterware(String root) {
    var file = packageConfigOf(root);
    if (file == null) return null;
    try {
      var json = jsonDecode(file.readAsStringSync());
      if (json is! Map<String, Object?>) return null;
      var packages = json['packages'];
      if (packages is! List) return null;
      // A path dependency's rootUri is relative to the config file, so the
      // same string in two checkouts can name two trees. Resolved, it can be
      // compared with another checkout's.
      var resolved = [
        for (var package in packages)
          if (package case {'name': String name, 'rootUri': String rootUri}
              when const {'flutterware', 'flutterware_app'}.contains(name))
            '$name=${file.absolute.uri.resolve(rootUri)}',
      ]..sort();
      return resolved.isEmpty ? null : resolved.join(' ');
    } on FormatException {
      // A resolution being rewritten under the read is half a file, not an
      // answer. Saying nothing is right: the next call reads a whole one.
      return null;
    } on FileSystemException {
      return null;
    }
  }

  /// [result] with one more text block on the end of its content.
  ///
  /// Spread rather than rebuilt through `CallToolResult(...)`: that constructor
  /// takes four fields today, and a result also carrying a `meta` or a
  /// `structuredContent` would have them dropped — silently, and only on the
  /// stale path, which is the one nothing exercises. `content` is named by the
  /// MCP schema rather than by this client library, so the literal is the
  /// stable spelling; the cast is an extension type over its own wire map.
  ///
  /// [first] puts it ahead of everything else instead.
  @visibleForTesting
  static CallToolResult withNote(
    CallToolResult result,
    String note, {
    bool first = false,
  }) => CallToolResult.fromMap({
    ...(result as Map<String, Object?>),
    'content': first
        ? [TextContent(text: note), ...result.content]
        : [...result.content, TextContent(text: note)],
  });

  /// What to say when a server older than the project's flutterware answers.
  ///
  /// Deliberately on every reply while it lasts rather than once: the reader
  /// who needs it is the one holding a confusing answer, and there is no
  /// saying in advance which call that will be. It ends by reconnecting, which
  /// is the only thing that can end it — an MCP client cannot re-exec its
  /// server mid-session, and this process cannot re-link itself.
  ///
  /// [startedIn] is the checkout the server was started in, when that is not
  /// the one it is answering about. Reconnecting cannot help there on its
  /// own: the client starts the next server in the same place, and it builds
  /// from the same resolution.
  static String? staleResolutionNote({
    required String seen,
    required String resolved,
    String? startedIn,
  }) {
    if (seen == resolved) return null;
    var cause = startedIn == null
        ? 'the project has resolved a different flutterware since this MCP '
              'server started'
        : 'this checkout resolves a different flutterware from $startedIn, '
              'where this MCP server was started and built';
    var cure = startedIn == null
        ? 'reconnect the MCP client to bring this one up to date'
        : 'reconnecting brings this one up to date once $startedIn resolves '
              'the same flutterware';
    return 'Note: $cause, and the server still serves $flutterwareVersion out '
        'of the code it was built from. Anything that resolution changed is '
        'not in it — a plugin reported as declared with no implementation may '
        'be defined in the project and missing only here. `fw` in the same '
        'worktree is a fresh process and will answer correctly; $cure.';
  }

  /// Errors go back as tool results with [isError], not as protocol errors —
  /// "you named a plugin that does not exist" is something the model should
  /// read and correct, not a transport failure.
  static CallToolResult _error(String message) =>
      CallToolResult(isError: true, content: [TextContent(text: message)]);
}

/// Serves the tools on this process's stdio, completing when the client hangs
/// up.
///
/// The one implementation of "flutterware as an MCP server". `fw mcp` and
/// `app/bin/mcp.dart` both call it and neither adds anything, so the reachable
/// surface and the one the tests drive cannot come apart.
Future<void> serveMcpOnStdio({Directory? workingDirectory}) {
  var server = FlutterwareMcpServer(
    stdioChannel(input: stdin, output: stdout),
    workingDirectory: workingDirectory,
  );
  return server.done;
}
