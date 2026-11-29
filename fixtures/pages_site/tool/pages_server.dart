import 'dart:io';

import 'package:pages_site/pages_site.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

/// Serves the samples `fw compare` photographs, until standard input closes.
Future<void> main() async {
  var server = await shelf_io.serve(
    pagesHandler(web: Directory('web')),
    InternetAddress.loopbackIPv4,
    0,
  );
  print('fw-pages-port ${server.port}');
  await stdin.drain<void>();
  await server.close(force: true);
}
