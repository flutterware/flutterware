@TestOn('mac-os || linux')
library;

import 'dart:io';

import 'package:flutterware_app/src/pages/pages_server.dart';
import 'package:test/test.dart';

/// The pages command's lifecycle, with `sh` standing in for a server.
void main() {
  var environment = Platform.environment;

  test('the port line is read, and closing stdin ends the command', () async {
    var server = await PagesServer.start(
      argv: ['sh', '-c', 'echo starting; echo "fw-pages-port 4321"; cat'],
      workingDirectory: Directory.systemTemp.path,
      environment: environment,
    );
    expect(server.origin, Uri.parse('http://localhost:4321'));
    expect(server.output, contains('starting'));
    expect(await server.stop(timeout: const Duration(seconds: 5)), isTrue);
  });

  test('a command that never prints its port is quoted', () async {
    await expectLater(
      PagesServer.start(
        argv: ['sh', '-c', 'echo compiling; echo oops >&2; sleep 30'],
        workingDirectory: Directory.systemTemp.path,
        environment: environment,
        timeout: const Duration(seconds: 1),
      ),
      throwsA(
        isA<PagesServerFailed>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('printed no "fw-pages-port <port>" line in 1s'),
            contains('compiling'),
            contains('oops'),
          ),
        ),
      ),
    );
  });

  test('a command that exits first says how', () async {
    await expectLater(
      PagesServer.start(
        argv: ['sh', '-c', 'echo "no such sample"; exit 3'],
        workingDirectory: Directory.systemTemp.path,
        environment: environment,
      ),
      throwsA(
        isA<PagesServerFailed>().having(
          (e) => e.message,
          'message',
          allOf(contains('exited with code 3'), contains('no such sample')),
        ),
      ),
    );
  });

  test('a command that ignores its closed stdin is killed', () async {
    var server = await PagesServer.start(
      argv: ['sh', '-c', 'echo "fw-pages-port 4321"; exec sleep 30'],
      workingDirectory: Directory.systemTemp.path,
      environment: environment,
    );
    expect(
      await server.stop(timeout: const Duration(milliseconds: 300)),
      isFalse,
    );
  });
}
