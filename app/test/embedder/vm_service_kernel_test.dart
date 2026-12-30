@TestOn('!windows')
library;

import 'dart:io';

import 'package:flutterware_app/src/embedder/embedder_build.dart';
import 'package:flutterware_app/src/embedder/flutter_cache.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late Directory host;
  late Link link;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vm_service_kernel');
    host = Directory(p.join(dir.path, 'host'))..createSync();
    link = Link(p.join(host.path, 'vmservice_snapshot.dill'));
  });
  tearDown(() => dir.deleteSync(recursive: true));

  FlutterCache sdk(String name, {required bool withKernel}) {
    var cache = FlutterCache(p.join(dir.path, name));
    if (withKernel) {
      File(cache.vmServiceKernel)
        ..createSync(recursive: true)
        ..writeAsStringSync(name);
    }
    return cache;
  }

  test('the kernel beside the host is the one of the Flutter in use', () {
    linkVmServiceKernel(host.path, sdk('a', withKernel: true));
    expect(File(link.path).readAsStringSync(), 'a');

    linkVmServiceKernel(host.path, sdk('b', withKernel: true));
    linkVmServiceKernel(host.path, sdk('b', withKernel: true));
    expect(File(link.path).readAsStringSync(), 'b');
    expect(host.listSync(), hasLength(1));
  });

  test('a Flutter without one leaves none', () {
    linkVmServiceKernel(host.path, sdk('a', withKernel: true));
    linkVmServiceKernel(host.path, sdk('old', withKernel: false));
    expect(host.listSync(), isEmpty);
  });
}
