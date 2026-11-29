import 'dart:io';

import 'package:pages_site/pages_site.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

/// Serves the samples `fw compare` photographs, until standard input closes.
///
/// On a free port, or on the port given as the only argument.
Future<void> main(List<String> args) async {
  var server = await shelf_io.serve(
    pagesHandler(web: Directory('web')),
    InternetAddress.loopbackIPv6,
    args.isEmpty ? 0 : int.parse(args.single),
  );
  print('fw-pages-origin http://[::1]:${server.port}');
  await stdin.drain<void>();
  await server.close(force: true);
}
