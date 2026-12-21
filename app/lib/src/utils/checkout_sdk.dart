import 'dart:io';

import 'package:path/path.dart' as p;

import 'flutter_sdk.dart';
import 'sdk_pins.dart';

/// The Flutter SDK a checkout runs on, which is not always the one running.
///
/// The invocation names the SDK for the checkout it was started in — see
/// [FlutterSdkPath.findSdk]. Some work is about another checkout of the same
/// repository, which the invocation named no SDK for: the base of a
/// comparison, or the worktree an MCP client says its session works in while
/// the server was started in the main checkout. When that checkout pins the
/// same Flutter as the one running, or pins none, it runs on the running one.
/// When it pins another, running it on this one fails in pub
/// (`Because app requires Flutter SDK version …`) or in the compiler (`The
/// language version 3.15 … is too high`), so it runs on the one it pins.
///
/// That SDK is taken from **beside the running one**, and from nowhere else.
/// fvm, asdf and mise each keep the versions they install side by side, in a
/// directory named for the version (`~/fvm/versions/3.52.0-0.2.pre`), so the
/// directory the running SDK sits in is where the version manager that
/// started this process keeps the others. No `PATH`, no `FLUTTER_HOME`, no
/// version manager's settings: where the running one came from is the only
/// place looked. A CI job that installs Flutter itself can put the base's
/// there too.
///
/// When the pinned one is not there, the checkout runs on the running one and
/// [missing] says so, with what to install where. Whoever opens the checkout
/// decides whether that is a note or a refusal.
class CheckoutSdk {
  const CheckoutSdk._({
    required this.sdk,
    required this.running,
    this.pin,
    this.missing = false,
  });

  /// The SDK [checkout] runs on, when [running] is the one the invocation
  /// named for [startedIn].
  ///
  /// [packagePath] is where the pin is looked for from, walking up to the
  /// checkout's top level — see [SdkPin.of]. The checkout [startedIn] is read
  /// from the same place, because a pin both checkouts share is the one the
  /// invocation already answered for, whatever the running SDK is called.
  static CheckoutSdk of(
    String checkout, {
    required FlutterSdkPath running,
    required String startedIn,
    String packagePath = '.',
  }) {
    var pin = SdkPin.of(checkout, packagePath: packagePath);
    if (pin == null ||
        _isRunning(pin.version, running) ||
        SdkPin.of(startedIn, packagePath: packagePath)?.version ==
            pin.version) {
      return CheckoutSdk._(sdk: running, running: running, pin: pin);
    }
    if (besideRunning(running, pin.version) case var beside?) {
      return CheckoutSdk._(sdk: beside, running: running, pin: pin);
    }
    return CheckoutSdk._(
      sdk: running,
      running: running,
      pin: pin,
      missing: true,
    );
  }

  /// The SDK to run the checkout on.
  final FlutterSdkPath sdk;

  /// The SDK the invocation named.
  final FlutterSdkPath running;

  /// What the checkout pins, or null when it pins nothing.
  final SdkPin? pin;

  /// Whether the checkout pins another Flutter than [running] that is not
  /// installed beside it, so [sdk] is [running] for want of it.
  final bool missing;

  /// Whether [sdk] is another SDK than the one running.
  bool get isOther => sdk != running;

  /// The running SDK in a sentence: `Flutter 3.52.0-0.1.pre`.
  String get ranOn => switch (running.version) {
    var version? => 'Flutter $version',
    null => 'the Flutter at ${running.root}',
  };

  /// What to tell a reader when the pinned Flutter is [missing], or null when
  /// it is not.
  ///
  /// [subject] is how the checkout is called: `The base`, `This checkout`.
  /// [outcome] says what running it on [ranOn] did, and [then] what
  /// installing the pinned one will change, after a comma.
  String? problem(String subject, {String outcome = '', String then = ''}) {
    var pin = this.pin;
    if (!missing || pin == null) return null;
    var install = switch (p.basename(pin.file)) {
      '.fvmrc' || 'fvm_config.json' => ' (`fvm install ${pin.version}`)',
      _ => '',
    };
    return '$subject pins Flutter ${pin.version} in ${pin.file}, and '
        'flutterware runs on $ranOn, with no Flutter ${pin.version} '
        'installed beside it in ${p.dirname(running.root)}.'
        '${outcome.isEmpty ? '' : ' $outcome'}'
        ' Install Flutter ${pin.version} there$install'
        '${then.isEmpty ? '.' : ', $then.'}';
  }

  /// The SDK [version] names in the directory [running] sits in, or null when
  /// there is no valid one there.
  ///
  /// A version that would lead out of that directory is no version.
  static FlutterSdkPath? besideRunning(FlutterSdkPath running, String version) {
    var versions = p.dirname(running.root);
    var candidate = p.normalize(p.join(versions, version));
    if (!p.isWithin(versions, candidate)) return null;
    var sdk = FlutterSdkPath(candidate);
    return File(sdk.flutter).existsSync() && File(sdk.dart).existsSync()
        ? sdk
        : null;
  }

  /// Whether [running] is the SDK [version] names: by the directory it sits
  /// in, which is how a version manager names a channel (`stable`), or by
  /// the version it records.
  static bool _isRunning(String version, FlutterSdkPath running) =>
      p.basename(running.root) == version || running.version == version;
}
