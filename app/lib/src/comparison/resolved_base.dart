import 'dart:io';

import 'package:path/path.dart' as p;

import '../utils/checkout_sdk.dart';
import '../utils/flutter_sdk.dart';
import 'base_checkout.dart';

/// The base of a comparison, checked out and resolved with the Flutter it
/// pins.
///
/// One way for both surfaces, `fw compare` and the studio's panel, which each
/// resolved their own base with the running SDK. A branch that moves Flutter
/// could then not be compared at all: the base's `pub get` refused the
/// running SDK (`Because app requires Flutter SDK version …`) and nothing was
/// rendered. Now the base runs on what it pins, from beside the running SDK —
/// see [CheckoutSdk] — and when that is not installed, the refusal says which
/// two SDKs and what to install where.
class ResolvedBase {
  const ResolvedBase({required this.checkout, required this.sdk});

  final BaseCheckout checkout;

  /// The SDK the base runs on.
  final CheckoutSdk sdk;

  /// The base at [sha] of the repository at [repoRoot], which runs on
  /// [running], ready to render.
  ///
  /// [packagePath] is where the pin is read from, in both checkouts.
  /// [onResolving] is called before `pub get` runs, which is the slow part.
  static Future<ResolvedBase> ensure({
    required String repoRoot,
    required String sha,
    required FlutterSdkPath running,
    String packagePath = '.',
    String? cacheRoot,
    void Function()? onResolving,
  }) async {
    CheckoutSdk sdkOf(String checkout) => CheckoutSdk.of(
      checkout,
      running: running,
      startedIn: repoRoot,
      packagePath: packagePath,
    );
    var checkout = await BaseCheckout.ensure(
      repoRoot: repoRoot,
      sha: sha,
      cacheRoot: cacheRoot ?? BaseCheckout.defaultRoot,
      // A base is shared by every comparison on the machine, and the SDK one
      // of them resolves it with can be another's: two worktrees on two
      // Flutters comparing against one commit, or a pinned SDK installed
      // since the last run.
      outdated: (path) => resolvedWith(path) != sdkOf(path).sdk.root,
      resolve: (path) async {
        var sdk = sdkOf(path);
        // fvm's link to the SDK, which `.gitignore` hides, so a fresh checkout
        // has none. Written for the people and editors that open the base,
        // and read back as the SDK it was resolved with.
        var link = Link(p.join(path, '.fvm', 'flutter_sdk'));
        if (link.existsSync()) link.deleteSync();
        link
          ..parent.createSync(recursive: true)
          ..createSync(sdk.sdk.root);
        onResolving?.call();
        // The base is the same resolution as the head, but it is a
        // *different directory*, and pub resolves per directory.
        var result = await Process.run(sdk.sdk.flutter, [
          'pub',
          'get',
        ], workingDirectory: path);
        if (result.exitCode != 0) {
          var failed = sdk.isOther
              ? 'pub get failed in the base checkout, on the Flutter '
                    '${sdk.pin!.version} it pins'
              : 'pub get failed in the base checkout';
          throw BaseCheckoutError(
            sdk.problem(
                  'The base',
                  outcome: 'On ${sdk.ranOn}, $failed.',
                  then: 'and the base is rendered with it',
                ) ??
                '$failed.',
            details: '${result.stderr}'.trim(),
          );
        }
      },
    );
    return ResolvedBase(checkout: checkout, sdk: sdkOf(checkout.path));
  }

  /// The SDK the base at [checkout] was resolved with, or null when nothing
  /// says.
  static String? resolvedWith(String checkout) {
    try {
      return p.canonicalize(
        Link(p.join(checkout, '.fvm', 'flutter_sdk')).targetSync(),
      );
    } on FileSystemException {
      return null;
    }
  }
}
