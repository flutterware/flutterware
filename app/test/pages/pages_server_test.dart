@TestOn('mac-os || linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutterware_app/src/pages/pages_server.dart';
import 'package:test/test.dart';

import '../support/stranger.dart';

/// The pages command's lifecycle, with `sh` standing in for a server.
void main() {
  var environment = Platform.environment;

  test('the origin line is read as the place to reach the server', () async {
    var server = await PagesServer.start(
      argv: ['sh', '-c', 'echo "fw-pages-origin http://[::1]:4321/"; cat'],
      workingDirectory: Directory.systemTemp.path,
      environment: environment,
    );
    expect(server.origin, Uri.parse('http://[::1]:4321'));
    expect(
      server.origin.resolve('/site/home').toString(),
      'http://[::1]:4321/site/home',
    );
    expect(await server.stop(timeout: const Duration(seconds: 5)), isTrue);
  });

  test('an origin line that names no origin is refused', () async {
    await expectLater(
      PagesServer.start(
        argv: ['sh', '-c', 'echo "fw-pages-origin [::1]:4321/index"; cat'],
        workingDirectory: Directory.systemTemp.path,
        environment: environment,
      ),
      throwsA(
        isA<PagesServerFailed>().having(
          (e) => e.message,
          'message',
          contains(
            '"[::1]:4321/index" is not an origin such as http://[::1]:51234',
          ),
        ),
      ),
    );
  });

  test('the index is read where the command serves, not from a stranger on '
      'the same port of the other loopback', () async {
    var (:ours, :stranger) = await portBesideStranger();
    addTearDown(() => ours.close(force: true));
    addTearDown(stranger.close);
    ours.listen((request) {
      request.response
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode({
            'samples': [
              {'id': 'site/home', 'path': '/site/home'},
            ],
          }),
        )
        ..close();
    });

    var server = await PagesServer.start(
      argv: [
        'sh',
        '-c',
        'echo "fw-pages-origin http://[::1]:${ours.port}"; cat',
      ],
      workingDirectory: Directory.systemTemp.path,
      environment: environment,
    );
    addTearDown(server.stop);
    var index = await server.index();
    expect(index.samples.map((sample) => sample.id), ['site/home']);
    expect(stranger.asked, isEmpty);
  });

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
            contains(
              'printed no "fw-pages-origin <origin>" or "fw-pages-port <port>" '
              'line in 1s',
            ),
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
