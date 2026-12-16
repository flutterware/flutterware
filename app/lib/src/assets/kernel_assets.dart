/// The `native_assets.json` a kernel is run against, in the format the VM's
/// `pkg/vm/lib/native_assets/` and the engine's `native_assets.cc` read.
///
/// `package:hooks_runner` carried this model until 2.0, which left it to each
/// tool: `flutter_tools` has its own since (`NativeAssetsManifest`), and so
/// does flutterware. Everything here runs on the host, for the host, so the
/// only target is [hostTarget].
library;

import 'dart:convert';
import 'dart:ffi' show Abi;

/// The host, as a native assets manifest names a target: `macos_arm64`.
final String hostTarget = Abi.current().toString();

class KernelAssets {
  KernelAssets([Iterable<KernelAsset>? assets]) : _assets = [...?assets];

  final List<KernelAsset> _assets;

  String toNativeAssetsFile() {
    var perTarget = <String, List<KernelAsset>>{};
    for (var asset in _assets) {
      (perTarget[asset.target] ??= []).add(asset);
    }
    return const JsonEncoder.withIndent('  ').convert({
      'format-version': [1, 0, 0],
      'native-assets': {
        for (var entry in perTarget.entries)
          entry.key: {for (var e in entry.value) e.id: e.path.toJson()},
      },
    });
  }
}

class KernelAsset {
  KernelAsset({required this.id, required this.target, required this.path});

  final String id;
  final String target;
  final KernelAssetPath path;
}

sealed class KernelAssetPath {
  const KernelAssetPath();

  List<String> toJson();
}

/// A library at [uri] on the machine the kernel runs on.
final class KernelAssetAbsolutePath extends KernelAssetPath {
  const KernelAssetAbsolutePath(this.uri);

  final Uri uri;

  @override
  bool operator ==(Object other) =>
      other is KernelAssetAbsolutePath && other.uri == uri;

  @override
  int get hashCode => uri.hashCode;

  @override
  List<String> toJson() => ['absolute', uri.toFilePath()];
}

/// A library the dynamic linker finds by its file name.
final class KernelAssetSystemPath extends KernelAssetPath {
  const KernelAssetSystemPath(this.uri);

  final Uri uri;

  @override
  bool operator ==(Object other) =>
      other is KernelAssetSystemPath && other.uri == uri;

  @override
  int get hashCode => uri.hashCode;

  @override
  List<String> toJson() => ['system', uri.toFilePath()];
}

/// Symbols already loaded in the process.
final class KernelAssetInProcess extends KernelAssetPath {
  const KernelAssetInProcess();

  @override
  List<String> toJson() => ['process'];
}

/// Symbols linked into the executable.
final class KernelAssetInExecutable extends KernelAssetPath {
  const KernelAssetInExecutable();

  @override
  List<String> toJson() => ['executable'];
}
