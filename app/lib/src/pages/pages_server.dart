import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutterware/plugins.dart';
import 'package:http/http.dart' as http;

import '../plugins/native/stack_service_core.dart' show lookUpTool;
import '../utils/terminal_environment.dart';
import 'pages_index.dart';

/// Why a pages command could not be used.
class PagesServerFailed implements Exception {
  PagesServerFailed(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The argv that runs [run] in a package, with [dart] for a script.
///
/// `dart run`, so build hooks run and a server that depends on native code
/// starts as it does in a terminal.
Future<List<String>> pagesArgv(StackRun run, {required String dart}) async {
  switch (run) {
    case CommandRun(:var command):
      return command;
    case ScriptRun(:var path, :var args):
      return [dart, 'run', path, ...args];
    case ToolRun(:var name, :var args):
      var found = await lookUpTool(name);
      if (found == null) {
        throw PagesServerFailed(
          '`$name` is not on the PATH a new terminal window has. Install it, '
          'or name its full path with StackRun.command.',
        );
      }
      return [found, ...args];
  }
}

/// One running pages command: the server a checkout's samples are read from.
///
/// Stopped by closing its standard input, never by a signal: a version
/// manager's `dart` passes no signal on to the VM it starts, so a killed
/// wrapper leaves the server running. Its output is read until it exits,
/// because a server writing to a pipe nobody reads any more fails on its next
/// line.
class PagesServer {
  PagesServer._(this._process, this.origin, this._output, this._exited);

  final Process _process;

  /// `http://localhost:<port>`.
  final Uri origin;

  final _Tail _output;
  final Future<int> _exited;

  var _stopped = false;

  /// What the command printed, its last lines.
  String get output => _output.text;

  /// Starts [argv] in [workingDirectory] and waits for its port line.
  ///
  /// Throws [PagesServerFailed] when the command exits first or prints no
  /// port within [timeout], quoting what it printed.
  static Future<PagesServer> start({
    required List<String> argv,
    required String workingDirectory,
    Duration timeout = const Duration(minutes: 2),
    Map<String, String>? environment,
  }) async {
    Process process;
    try {
      process = await Process.start(
        argv.first,
        argv.skip(1).toList(),
        workingDirectory: workingDirectory,
        environment: environment ?? await terminalEnvironmentToRun(argv.first),
        includeParentEnvironment: false,
      );
    } on ProcessException catch (e) {
      throw PagesServerFailed(
        '`${argv.join(' ')}` did not start: ${e.message}',
      );
    }
    var output = _Tail();
    var port = Completer<int>();
    void line(String text) {
      output.add(text);
      if (port.isCompleted) return;
      var match = _portLine.firstMatch(text.trim());
      if (match != null) port.complete(int.parse(match[1]!));
    }

    var drained = Future.wait([
      process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(line)
          .asFuture<void>()
          .catchError((_) {}),
      process.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(output.add)
          .asFuture<void>()
          .catchError((_) {}),
    ]);
    var exited = drained.then((_) => process.exitCode);
    var command = argv.join(' ');
    try {
      var found =
          await Future.any([
            port.future,
            exited.then<int>(
              (code) => throw PagesServerFailed(
                '`$command` exited with code $code before printing '
                '"$pagesPortLine <port>".${_quoted(output.text)}',
              ),
            ),
          ]).timeout(
            timeout,
            onTimeout: () => throw PagesServerFailed(
              '`$command` printed no "$pagesPortLine <port>" line in '
              '${timeout.inSeconds}s.${_quoted(output.text)}',
            ),
          );
      return PagesServer._(
        process,
        Uri(scheme: 'http', host: 'localhost', port: found),
        output,
        exited,
      );
    } catch (_) {
      await _end(process, exited, timeout: const Duration(seconds: 2));
      rethrow;
    }
  }

  static final _portLine = RegExp('^${RegExp.escape(pagesPortLine)} (\\d+)\$');

  static String _quoted(String output) => output.trim().isEmpty
      ? ' It printed nothing.'
      : ' It printed:\n${output.trimRight()}';

  /// The samples this server lists.
  Future<PagesIndex> index({http.Client? client}) async {
    var url = origin.resolve(pagesIndexPath);
    http.Response response;
    try {
      response = await (client?.get(url) ?? http.get(url)).timeout(
        const Duration(seconds: 30),
      );
    } on Exception catch (e) {
      throw PagesServerFailed('GET $pagesIndexPath failed: $e');
    }
    if (response.statusCode != 200) {
      throw PagesServerFailed(
        'GET $pagesIndexPath answered ${response.statusCode}.',
      );
    }
    try {
      return PagesIndex.parse(response.body);
    } on FormatException catch (e) {
      throw PagesServerFailed('$pagesIndexPath: ${e.message}');
    }
  }

  /// Closes the command's standard input and waits for it to exit.
  ///
  /// Returns false when it was still running after [timeout] and had to be
  /// killed.
  Future<bool> stop({Duration timeout = const Duration(seconds: 10)}) async {
    if (_stopped) return true;
    _stopped = true;
    return _end(_process, _exited, timeout: timeout);
  }

  static Future<bool> _end(
    Process process,
    Future<int> exited, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    try {
      await process.stdin.close();
    } on Object {
      // Already gone.
    }
    try {
      await exited.timeout(timeout);
      return true;
    } on TimeoutException {
      process.kill();
      try {
        await exited.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        process.kill(ProcessSignal.sigkill);
      }
      return false;
    }
  }
}

/// The last lines a command printed, bounded.
class _Tail {
  final _lines = <String>[];

  void add(String line) {
    _lines.add(line);
    if (_lines.length > 40) _lines.removeAt(0);
  }

  String get text => _lines.join('\n');
}
