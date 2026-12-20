import 'dart:collection';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../session/job.dart';
import '../../utils/list_files.dart';
import '../model/asset_catalog.dart';

/// One file the generator found.
class AssetSourceFile {
  AssetSourceFile({required this.key, required this.path});

  /// Relative to the package, with `/` on every platform:
  /// `assets/icons/home.png`. What the app loads it by.
  final String key;

  /// Absolute, for reading it.
  final String path;

  String get name => p.posix.basename(key);
}

/// One folder, and what is in it.
class AssetSourceFolder {
  AssetSourceFolder(this.key);

  /// Relative to the package, without a trailing `/`: `assets/icons`.
  final String key;

  String get name => p.posix.basename(key);

  /// Subfolders by name, sorted.
  final SplayTreeMap<String, AssetSourceFolder> folders = SplayTreeMap();

  /// Files directly in this folder, sorted by name.
  final List<AssetSourceFile> files = [];

  bool get isEmpty => files.isEmpty && folders.values.every((f) => f.isEmpty);
}

/// Every file under [directory] in the package at [packageRoot], as a tree.
///
/// Left out, so that the tree is what ships and is the same on every machine:
///
/// - hidden files and folders, `.DS_Store` and the like;
/// - density folders such as `2.0x/` and `3.0x/`, whose files are variants of
///   the one beside the folder, which Flutter finds on its own;
/// - files git ignores, and symbolic links.
AssetSourceFolder readAssetSource(String packageRoot, String directory) {
  var absolute = p.normalize(p.join(packageRoot, directory));
  if (!Directory(absolute).existsSync()) {
    throw ActionRefusal(
      'There is no folder "$directory" in ${p.basename(packageRoot)}. Create '
      'it, or set directory: on its AssetsPackage in tool/flutterware.dart.',
    );
  }

  var rootKey = p.posix.joinAll(
    p.split(p.relative(absolute, from: packageRoot)),
  );
  var root = AssetSourceFolder(rootKey);
  for (var file in listFilesInDirectory(absolute)) {
    var segments = p.split(p.relative(file.path, from: absolute));
    if (segments.any((s) => s.startsWith('.'))) continue;
    var folders = segments.sublist(0, segments.length - 1);
    if (folders.any(isDensityFolder)) continue;

    var folder = root;
    for (var name in folders) {
      folder = folder.folders.putIfAbsent(
        name,
        () => AssetSourceFolder('${folder.key}/$name'),
      );
    }
    folder.files.add(
      AssetSourceFile(
        key: '${folder.key}/${segments.last}',
        path: p.normalize(p.absolute(file.path)),
      ),
    );
  }

  void sort(AssetSourceFolder folder) {
    folder.files.sort((a, b) => a.name.compareTo(b.name));
    folder.folders.values.forEach(sort);
  }

  sort(root);
  return root;
}

/// `2.0x`, `3x`: a folder whose files are density variants.
bool isDensityFolder(String name) => AssetCatalog.parseScale(name) != null;
