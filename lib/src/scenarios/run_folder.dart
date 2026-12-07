import 'package:path/path.dart' as p;

import 'report.dart';

/// [run] as found in [directory], the folder its `run.json` was read from.
///
/// A run names each artifact by where it wrote it, under its package's
/// [ScenarioRunPackage.output]. A run kept by copying its folder elsewhere
/// still names the original, and once flutterware prunes that one, a reader
/// following the paths finds nothing where the copy has every file. So a
/// package whose recorded output is another folder is moved onto
/// [directory]: a path under the recorded output becomes the same path under
/// [directory], written as a run writes it, relative to [root] when it lands
/// inside it and absolute otherwise. A path outside the recorded output is
/// left as it is.
///
/// [root] is the worktree a run's relative paths resolve against, and a
/// relative [directory] resolves against it too.
ScenarioRunResult relocateScenarioRun(
  ScenarioRunResult run, {
  required String directory,
  required String root,
}) {
  var base = p.normalize(p.absolute(root));
  String absolute(String path) =>
      p.normalize(p.isAbsolute(path) ? path : p.join(base, path));
  var here = absolute(directory);
  return run.carrying([
    for (var package in run.packages)
      // A report from before runs recorded their output names no folder to
      // move out of.
      if (package.output.isEmpty || p.equals(absolute(package.output), here))
        package
      else
        package.movedTo(here, (path) {
          var from = absolute(package.output);
          var at = absolute(path);
          if (!p.isWithin(from, at)) return path;
          var moved = p.join(here, p.relative(at, from: from));
          return p.isWithin(base, moved)
              ? p.relative(moved, from: base)
              : moved;
        }),
  ]);
}
