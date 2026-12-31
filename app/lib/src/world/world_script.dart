import 'dart:async';
import 'dart:convert';
import 'dart:io';

// ignore: implementation_imports
import 'package:flutterware/src/server/inspector.dart' show reassembleExtension;
// ignore: implementation_imports
import 'package:flutterware/src/world/protocol.dart';
import 'package:meta/meta.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';

import '../utils/run_dir.dart';
import '../utils/terminal_environment.dart';

/// A world script while it runs, from its owner's side: the process, and the
/// socket it declares its world on (`package:flutterware/src/world/
/// protocol.dart` has the wire).
///
/// One per opening. A restart closes this one and starts another, rather than
/// asking the script to run its body again: a script whose file changed since
/// it opened would otherwise restart as the old code, and nothing a script
/// kept in a global survives into the next opening by accident.
class WorldScriptProcess {
  WorldScriptProcess._(
    this.process,
    this._socket,
    this.messages,
    this._serviceInfo,
    this._said,
  ) {
    process.exitCode.then((code) => _exited = code).ignore();
  }

  final Process process;
  final Socket _socket;

  /// Its exit code, once it has exited.
  int? _exited;

  /// The last thing it said that was not a stack frame: what an exit is
  /// quoted with.
  final LastSaid _said;

  /// Where the script's VM says how to reach its service — what [reload]
  /// speaks to.
  final String _serviceInfo;
  Future<VmService>? _service;

  /// Everything the script declares, in order, from `hello` to `closed`.
  final Stream<Map<String, Object?>> messages;

  static var _count = 0;

  /// Runs [file] in the package at [packageRoot] with [dart] — `dart run`, so
  /// it resolves and runs its build hooks as any script of that package does —
  /// and answers once it has connected. The world opens when it is sent
  /// [WorldMessage.open]. [onOutput] gets what it prints: its server's log,
  /// usually. [onProgress] gets what `dart run` is doing before the script
  /// runs, once: its build hooks, which can take minutes.
  ///
  /// A script that has not connected after [connectTimeout] is killed, and
  /// the failure says what it was doing: the build hooks, or the last line it
  /// printed. Left running, `dart run` would go on building in the background
  /// with nothing waiting for it.
  ///
  /// In a new terminal's environment, whoever owns the world: the build hooks
  /// rerun from scratch whenever `PATH`, `HOME`, `TMPDIR` or `ANDROID_HOME`
  /// differ from the last run's, and a world owned by an MCP server that a
  /// desktop app had started spent 50 s rebuilding a native library on every
  /// opening. See [terminalEnvironment].
  ///
  /// Never `dart run --resident`, though it starts a large script several
  /// times faster: since Dart 3.15 the VM cannot hot-reload what the
  /// resident compiler compiled. The script's VM compiles it, and then
  /// reloads it.
  static Future<WorldScriptProcess> start({
    required String dart,
    required String packageRoot,
    required String file,
    void Function(String line)? onOutput,
    void Function(String message)? onProgress,
    Duration connectTimeout = const Duration(minutes: 2),
  }) async {
    var name = 'world-$pid-${_count++}';
    var socketPath = checkSocketPath(p.join(flutterwareRunDir(), '$name.sock'));
    var serviceInfo = p.join(flutterwareRunDir(), '$name.service.json');
    if (File(serviceInfo).existsSync()) File(serviceInfo).deleteSync();
    if (File(socketPath).existsSync()) File(socketPath).deleteSync();
    var environment = await terminalEnvironmentToRun(dart);
    var server = await ServerSocket.bind(
      InternetAddress(socketPath, type: InternetAddressType.unix),
      0,
    );
    Process process;
    try {
      process = await Process.start(
        dart,
        [
          'run',
          // A service on loopback, for [reload] alone.
          '--enable-vm-service=0',
          '--no-dds',
          '--write-service-info=$serviceInfo',
          file,
        ],
        workingDirectory: packageRoot,
        environment: {...environment, worldSocketVariable: socketPath},
        includeParentEnvironment: false,
      );
    } on Object {
      await server.close();
      rethrow;
    }
    var said = LastSaid();
    var hooks = BuildHooksWatch(
      onSeen: () => onProgress?.call(runningBuildHooks),
    );
    for (var stream in [process.stdout, process.stderr]) {
      stream
          .transform(utf8.decoder)
          // Before the line split: `Running build hooks...` has no newline
          // after it, so as a line it arrives only with the script's first
          // line, which is after the hooks.
          .map(hooks.watch)
          .transform(const LineSplitter())
          .map(withoutToolNoise)
          .where((line) => line != null)
          .cast<String>()
          .listen((line) {
            said.add(line);
            onOutput?.call(line);
          });
    }
    // Refused before it connects — a compile error, a missing dependency —
    // the script exits, and what it printed is the reason. Kept by the script
    // and destroyed by [close].
    // ignore: close_sinks
    Socket socket;
    try {
      socket = await Future.any([
        server.first,
        process.exitCode.then<Socket>((code) => throw WorldScriptExited(code)),
      ]).timeout(connectTimeout);
    } on TimeoutException {
      process.kill();
      // Gone before the failure is reported, so nothing of it is left
      // building; a process that will not die is not waited on for long.
      await process.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () => -1,
      );
      throw WorldScriptNotConnected(
        connectTimeout,
        buildingHooks: hooks.seen,
        lastSaid: said.line,
      );
    } finally {
      await server.close();
      if (File(socketPath).existsSync()) File(socketPath).deleteSync();
    }
    var messages = socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .map(decodeWorldMessage)
        .asBroadcastStream();
    return WorldScriptProcess._(process, socket, messages, serviceInfo, said);
  }

  void send(String type, [Map<String, Object?> fields = const {}]) {
    try {
      _socket.writeln(encodeWorldMessage(type, fields));
    } on Object {
      // The script is gone; its exit says so.
    }
  }

  /// Hot-reloads the script from the source on disk, as the VM does: every
  /// function and method runs its new code from its next call — the server
  /// the script hosts, what its actions call — while the state it holds
  /// stays. Its body does not run again, and a closure made before the
  /// reload keeps its old body; so every `FlutterwareServer.onReassemble`
  /// callback then runs ([reassembleExtension]), and a server builds its
  /// router and middleware again from the new code.
  ///
  /// Answers how long the code took to reload, and how long the reassemble
  /// callbacks then took to rebuild on it.
  ///
  /// Throws a [WorldScriptReloadFailed] with the compiler's words when the
  /// source does not compile, and the script runs on as it was; with the
  /// VM's when it refused to reload at all; or with what a reassemble
  /// callback threw, once the code is in.
  ///
  /// A reload the VM will not run — the script already reloading, from a
  /// hot reloader of the project's own running inside it, or its compiler
  /// tripping over that reload's — waits and goes after it, for up to
  /// [busyFor]. A script that exits meanwhile is said to have, with its exit
  /// code and the last thing it said: all a reload is left with otherwise is
  /// a connection refused by a VM that is not there.
  Future<({Duration code, Duration reassemble})> reload({
    Duration busyFor = const Duration(seconds: 10),
  }) async {
    var watch = Stopwatch()..start();
    try {
      return await _reload(watch, busyFor);
    } on Object catch (error) {
      // The source is the source, whatever became of the script since; any
      // other failure may be the VM going, its connection with it.
      if (error case WorldScriptReloadFailed(
        exited: null,
        refused: false,
        reloaded: false,
      )) {
        rethrow;
      }
      if (error is! WorldScriptReloadFailed || error.exited == null) {
        if (await _exitedWithin(const Duration(seconds: 1)) case var code?) {
          throw _exitFailure(code);
        }
      }
      rethrow;
    }
  }

  Future<({Duration code, Duration reassemble})> _reload(
    Stopwatch watch,
    Duration busyFor,
  ) async {
    var isolates =
        (await (await _live()).getVM()).isolates ?? const <IsolateRef>[];
    // One reload per isolate group: the isolates of a group share code.
    var groups = <String>{};
    for (var isolate in isolates) {
      if (!groups.add(isolate.isolateGroupId ?? isolate.id!)) continue;
      var report = await reloadWhenFree(
        // Asked for again each time: a connection that dropped is made
        // again.
        () async => (await _live()).reloadSources(isolate.id!),
        busyFor: busyFor,
      );
      if (report.success != true) {
        var notices = [
          for (var notice in report.json?['notices'] as List? ?? const [])
            if (notice case {'message': String message}) message,
        ];
        var said = notices.join('\n');
        // Not every failed report is the source: the VM also turns down a
        // change it cannot make in place, which only a restart takes.
        throw WorldScriptReloadFailed(
          notices.isEmpty ? 'The VM refused the reload.' : said,
          refused: !_compilerError.hasMatch(said),
        );
      }
    }
    var code = watch.elapsed;
    var service = await _live();
    for (var ref in isolates) {
      var isolate = await service.getIsolate(ref.id!);
      if (!(isolate.extensionRPCs ?? const []).contains(reassembleExtension)) {
        continue;
      }
      try {
        await service.callServiceExtension(
          reassembleExtension,
          isolateId: ref.id,
        );
      } on RPCError catch (error) {
        throw WorldScriptReloadFailed(
          error.details ?? error.message,
          reloaded: true,
        );
      }
    }
    return (code: code, reassemble: watch.elapsed - code);
  }

  /// The connection to the script's VM, made again once one has dropped.
  Future<VmService> _live() {
    if (_service case var live?) return live;
    var live = _service = _connect();
    live.then((service) => service.onDone).then((_) {
      if (identical(_service, live)) _service = null;
    }).ignore();
    return live;
  }

  Future<VmService> _connect() async {
    // The file a script that died leaves names a port nothing listens on.
    if (_exited case var code?) throw _exitFailure(code);
    // The VM creates the file before it writes it: empty, or half written,
    // is not there yet.
    var uri = _serviceUri();
    for (var waited = 0; uri == null; waited++) {
      if (waited == 100) {
        throw WorldScriptReloadFailed(
          'The world script has no VM service to reload it through.',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      uri = _serviceUri();
    }
    return vmServiceConnectUri(
      '${uri.replace(scheme: 'ws', path: '${uri.path}ws')}',
    );
  }

  /// Where the script's VM service is, once the VM has written it.
  Uri? _serviceUri() {
    try {
      return switch (jsonDecode(File(_serviceInfo).readAsStringSync())) {
        {'uri': String uri} => Uri.parse(uri),
        _ => null,
      };
    } on Object {
      return null;
    }
  }

  Future<int?> _exitedWithin(Duration wait) async =>
      _exited ??
      await process.exitCode
          .then<int?>((code) => code)
          .timeout(wait, onTimeout: () => null);

  WorldScriptReloadFailed _exitFailure(int code) => WorldScriptReloadFailed(
    [
      'The world script exited ($code) during the reload.',
      if (_said.line case var line?) 'It last said: $line',
    ].join(' '),
    exited: code,
  );

  /// Asks the script to close — its `onClose` callbacks run — and waits for
  /// it to go, killing it if it has not after [timeout].
  Future<void> close({Duration timeout = const Duration(seconds: 15)}) async {
    _service?.then((service) => service.dispose()).ignore();
    if (File(_serviceInfo).existsSync()) File(_serviceInfo).deleteSync();
    send(WorldMessage.close);
    await _socket.flush().catchError((Object _) {});
    await process.exitCode.timeout(
      timeout,
      onTimeout: () {
        process.kill();
        return -1;
      },
    );
    _socket.destroy();
  }
}

/// Runs [reload] — one `reloadSources` — and again while the VM will not
/// run it, for up to [busyFor]: already reloading, from a hot reloader of the
/// project's own inside the script, or its compiler tripping over that
/// reload's (`Bad state: No element`). A compile error is not that, and is
/// thrown at once: the compiler says what is wrong where, a line of the
/// source.
@visibleForTesting
Future<T> reloadWhenFree<T>(
  Future<T> Function() reload, {
  Duration busyFor = const Duration(seconds: 10),
  Duration pause = const Duration(milliseconds: 200),
}) async {
  var waited = Stopwatch()..start();
  while (true) {
    try {
      return await reload();
    } on RPCError catch (error) {
      var said = [error.message, ?error.details].join('\n');
      if (_compilerError.hasMatch(said)) {
        throw WorldScriptReloadFailed(error.details ?? error.message);
      }
      if (waited.elapsed < busyFor) {
        await Future<void>.delayed(pause);
        continue;
      }
      throw WorldScriptReloadFailed(
        [
          error.code == RPCErrorKind.kIsolateIsReloading.code
              ? 'The script was still reloading after ${busyFor.inSeconds} s. '
                    'Most likely another reloader is running inside it.'
              : 'The VM would not reload the script, and still would not '
                    'after ${busyFor.inSeconds} s.',
          '${error.message} (${error.code})',
          ?error.details,
        ].join('\n'),
        refused: true,
      );
    }
  }
}

/// How the compiler names a mistake: `lib/world.dart:17:22: Error: …`.
final _compilerError = RegExp(r':\d+:\d+: Error: ');

/// A reload that did not go through, with what was said: the compiler's
/// words, the VM's, or what a reassemble callback threw.
class WorldScriptReloadFailed implements Exception {
  WorldScriptReloadFailed(
    this.message, {
    this.reloaded = false,
    this.refused = false,
    this.exited,
  });

  final String message;

  /// The script's exit code, when it exited during the reload.
  final int? exited;

  /// Whether the code reloaded and a handler then failed to build again,
  /// rather than the code not compiling.
  final bool reloaded;

  /// Whether the VM would not reload at all — the script already reloading,
  /// in no state to — rather than the code not compiling.
  final bool refused;

  @override
  String toString() => message;
}

/// A world script that ended before it said anything.
class WorldScriptExited implements Exception {
  WorldScriptExited(this.exitCode);

  final int exitCode;

  @override
  String toString() => 'The world script exited ($exitCode) before it started.';
}

/// A world script that had not connected when the wait for it ran out, and
/// was killed: what it says is what the script was doing meanwhile.
class WorldScriptNotConnected implements Exception {
  WorldScriptNotConnected(
    this.waited, {
    this.buildingHooks = false,
    this.lastSaid,
  });

  /// How long it was given.
  final Duration waited;

  /// Whether `dart run` had said it was running the package's build hooks.
  final bool buildingHooks;

  /// The last line the script printed, when it printed one.
  final String? lastSaid;

  @override
  String toString() => [
    'The world script did not connect within ${_describe(waited)}.',
    if (buildingHooks)
      "`dart run` was still running the package's build hooks."
    else if (lastSaid case var line?)
      'It last said: $line',
  ].join(' ');

  static String _describe(Duration waited) {
    if (waited.inMinutes >= 1 && waited.inSeconds % 60 == 0) {
      return '${waited.inMinutes} minute${waited.inMinutes == 1 ? '' : 's'}';
    }
    if (waited.inSeconds >= 1) return '${waited.inSeconds} s';
    return '${waited.inMilliseconds} ms';
  }
}

/// What a held opening is told while `dart run` runs the build hooks.
const runningBuildHooks =
    "`dart run` is running the package's build hooks before the script.";

/// Looks for `Running build hooks...` in what `dart run` prints, chunk by
/// chunk as it is decoded, and says so once. A chunk may end in the middle
/// of it, so the tail of each is kept in front of the next.
@visibleForTesting
class BuildHooksWatch {
  BuildHooksWatch({required this.onSeen});

  final void Function() onSeen;

  /// Whether it has been seen.
  bool get seen => _seen;
  var _seen = false;
  var _tail = '';

  static const _notice = 'Running build hooks...';

  /// [chunk], as it was; the watch is in passing.
  String watch(String chunk) {
    if (!_seen) {
      var joined = _tail + chunk;
      if (joined.contains(_notice)) {
        _seen = true;
        onSeen();
      } else {
        _tail = joined.length > _notice.length
            ? joined.substring(joined.length - _notice.length + 1)
            : joined;
      }
    }
    return chunk;
  }
}

/// The last line a script said that was not a stack trace: of an uncaught
/// error, the error rather than its bottom frame; of the VM aborting, its
/// reason — `kernel_loader.cc: 352: error: Invalid kernel binary` — rather
/// than the native stack it dumps after it, which ends
/// `-- End of DumpStackTrace`.
@visibleForTesting
class LastSaid {
  String? line;

  void add(String said) {
    var trimmed = said.trim();
    if (trimmed.isEmpty || _trace.hasMatch(trimmed)) return;
    line = trimmed;
  }

  static final _trace = RegExp(
    // A Dart frame, and the gap between two.
    r'^(#\d+\s|<asynchronous suspension>$'
    // The VM's crash dump: its header, a native frame, its end.
    r'|=+ CRASH =+$|(version|pid|thread|os|isolate_instructions|fp|si_signo)='
    r'|pc 0x|-- End of DumpStackTrace)',
  );
}

/// [line] without what `dart run` says about itself, or null when that was
/// all of it. `Running build hooks...` ends in no newline, so it arrives glued
/// to the start of the script's own first line, sometimes twice. The VM's
/// banner about its service is the world's business, not the script's.
String? withoutToolNoise(String line) {
  if (line.startsWith('The Dart VM service is listening on') ||
      line.startsWith('The Dart DevTools debugger')) {
    return null;
  }
  var own = line.replaceFirst(_toolNoise, '');
  return own.isEmpty && own.length != line.length ? null : own;
}

final _toolNoise = RegExp(r'^(Running build hooks\.\.\.)+');
