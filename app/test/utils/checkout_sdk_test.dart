import 'dart:convert';
import 'dart:io';

import 'package:flutterware_app/src/utils/checkout_sdk.dart';
import 'package:flutterware_app/src/utils/flutter_sdk.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Which Flutter a checkout the invocation named no SDK for runs on: the one
/// it pins, from beside the running one.
void main() {
  late Directory root;
  late String versions;

  setUp(() {
    root = Directory.systemTemp.createTempSync('fw_checkout_sdk');
    versions = p.join(root.path, 'fvm', 'versions');
  });
  tearDown(() => root.deleteSync(recursive: true));

  /// An SDK installed as a version manager installs one: in [versions], in a
  /// directory named [name], recording [version].
  FlutterSdkPath install(String name, {String? version}) {
    var at = p.join(versions, name);
    for (var file in ['flutter', 'dart']) {
      File(p.join(at, 'bin', file)).createSync(recursive: true);
    }
    File(p.join(at, 'bin', 'cache', 'flutter.version.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({'frameworkVersion': version ?? name}));
    return FlutterSdkPath(at);
  }

  String checkout(String name, {String? pin}) {
    var dir = Directory(p.join(root.path, name))..createSync(recursive: true);
    if (pin != null) {
      File(p.join(dir.path, '.fvmrc')).writeAsStringSync('{"flutter": "$pin"}');
    }
    return dir.path;
  }

  test('a checkout that pins nothing runs on the running SDK', () {
    var running = install('3.52.0-0.1.pre');
    var sdk = CheckoutSdk.of(
      checkout('linked'),
      running: running,
      startedIn: checkout('main', pin: '3.52.0-0.1.pre'),
    );

    expect(sdk.sdk, running);
    expect(sdk.isOther, isFalse);
    expect(sdk.problem('This checkout'), isNull);
  });

  test('a checkout that pins the running SDK runs on it', () {
    var running = install('3.52.0-0.1.pre');
    var sdk = CheckoutSdk.of(
      checkout('linked', pin: '3.52.0-0.1.pre'),
      running: running,
      startedIn: checkout('main'),
    );

    expect(sdk.sdk, running);
  });

  test('a checkout that pins another Flutter runs on it, from beside the '
      'running one', () {
    var running = install('3.52.0-0.1.pre');
    var pinned = install('3.52.0-0.2.pre');
    var sdk = CheckoutSdk.of(
      checkout('linked', pin: '3.52.0-0.2.pre'),
      running: running,
      startedIn: checkout('main', pin: '3.52.0-0.1.pre'),
    );

    expect(sdk.sdk, pinned);
    expect(sdk.isOther, isTrue);
    expect(sdk.missing, isFalse);
  });

  test('one not installed there leaves the running SDK, and says what to '
      'install where', () {
    var running = install('3.52.0-0.1.pre');
    var sdk = CheckoutSdk.of(
      checkout('linked', pin: '3.52.0-0.2.pre'),
      running: running,
      startedIn: checkout('main', pin: '3.52.0-0.1.pre'),
    );

    expect(sdk.sdk, running);
    expect(sdk.missing, isTrue);
    var problem = sdk.problem(
      'This checkout',
      outcome: 'This answer ran on ${sdk.ranOn}.',
      then: 'and the next call runs on it',
    );
    expect(
      problem,
      'This checkout pins Flutter 3.52.0-0.2.pre in .fvmrc, and flutterware '
      'runs on Flutter 3.52.0-0.1.pre, with no Flutter 3.52.0-0.2.pre '
      'installed beside it in $versions. This answer ran on Flutter '
      '3.52.0-0.1.pre. Install Flutter 3.52.0-0.2.pre there (`fvm install '
      '3.52.0-0.2.pre`), and the next call runs on it.',
    );
  });

  // The running SDK can be anywhere and called anything — a CI image's
  // Flutter, one on PATH. The invocation chose it for the checkout it was
  // started in, so a checkout that pins what that one pins runs on it too.
  test('the pin of the checkout the invocation was started in is the '
      'running one, whatever it is called', () {
    var running = install('flutter', version: '3.38.0');
    var sdk = CheckoutSdk.of(
      checkout('linked', pin: 'stable'),
      running: running,
      startedIn: checkout('main', pin: 'stable'),
    );

    expect(sdk.sdk, running);
    expect(sdk.missing, isFalse);
  });

  test('a channel is the directory a version manager keeps it in', () {
    var running = install('stable', version: '3.38.0');
    var beta = install('beta', version: '3.39.0-0.1.pre');
    var main = checkout('main', pin: 'stable');

    expect(
      CheckoutSdk.of(
        checkout('a', pin: 'stable'),
        running: running,
        startedIn: main,
      ).sdk,
      running,
    );
    expect(
      CheckoutSdk.of(
        checkout('b', pin: 'beta'),
        running: running,
        startedIn: main,
      ).sdk,
      beta,
    );
  });

  test('a pin that leads out of the directory names no SDK', () {
    var running = install('3.52.0-0.1.pre');
    install('3.52.0-0.2.pre');
    Directory(p.join(root.path, 'elsewhere')).createSync();
    for (var name in ['flutter', 'dart']) {
      File(p.join(root.path, 'elsewhere', 'bin', name))
          .createSync(recursive: true);
    }

    expect(
      CheckoutSdk.besideRunning(running, p.join('..', '..', 'elsewhere')),
      isNull,
    );
  });
}
