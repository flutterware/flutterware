import 'dart:convert';
import 'dart:io';

/// A free port on `::1`, and a stranger already listening on `127.0.0.1` at
/// the same port: what a shared machine can hold, such as a container's
/// published port or another project's test server.
///
/// [ours] is open on `::1`; close it to hand the port to a command. The
/// stranger answers every path, `/index.json` with a sample of its own, and
/// counts what it was asked.
Future<({HttpServer ours, Stranger stranger})> portBesideStranger() async {
  for (var attempt = 0; attempt < 20; attempt++) {
    var ours = await HttpServer.bind(InternetAddress.loopbackIPv6, 0);
    HttpServer theirs;
    try {
      theirs = await HttpServer.bind(InternetAddress.loopbackIPv4, ours.port);
    } on SocketException {
      await ours.close(force: true);
      continue;
    }
    return (ours: ours, stranger: Stranger._(theirs));
  }
  throw StateError('found no port free on both 127.0.0.1 and ::1');
}

class Stranger {
  Stranger._(this._server) {
    _server.listen((request) {
      asked.add(request.uri.path);
      var response = request.response;
      if (request.uri.path == '/index.json') {
        response.headers.contentType = ContentType.json;
        response.write(
          jsonEncode({
            'samples': [
              {'id': 'stranger/page', 'path': '/stranger/page'},
            ],
          }),
        );
      } else {
        response.headers.contentType = ContentType.html;
        response.write('<!doctype html><h1>Someone else</h1>');
      }
      response.close();
    });
  }

  final HttpServer _server;

  /// The paths it was asked for.
  final asked = <String>[];

  int get port => _server.port;

  Future<void> close() => _server.close(force: true);
}
