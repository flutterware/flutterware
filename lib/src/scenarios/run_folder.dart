import 'dart:math' as math;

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
/// [root] is the worktree this reader resolves relative paths against, and a
/// relative [directory] resolves against it too. The run may have executed
/// in another one: a baseline kept in another checkout, or a run downloaded
/// from CI. Its relative paths then name the recorded output by its last
/// segments, which is how they are recognised.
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
        package.movedTo(
          here,
          _mover(from: absolute(package.output), to: here, root: base),
        ),
  ]);
}

/// Where a path a run recorded under [from] is under [to], and any other path
/// as it was.
String Function(String) _mover({
  required String from,
  required String to,
  required String root,
}) {
  String under(String rest) {
    var moved = p.join(to, rest);
    return p.isWithin(root, moved) ? p.relative(moved, from: root) : moved;
  }

  var outputParts = p.split(from);
  return (path) {
    var at = p.normalize(p.isAbsolute(path) ? path : p.join(root, path));
    if (p.isWithin(from, at)) return under(p.relative(at, from: from));
    if (p.isAbsolute(path)) return path;
    // Relative to the worktree the run executed in: its first segments are
    // the last ones of the output, `admin/build/runs/17/…` under
    // `/elsewhere/admin/build/runs/17`.
    var parts = p.split(p.normalize(path));
    for (var k = math.min(parts.length, outputParts.length) - 1; k > 0; k--) {
      var tail = outputParts.length - k;
      var matches = true;
      for (var i = 0; i < k && matches; i++) {
        matches = parts[i] == outputParts[tail + i];
      }
      if (matches) return under(p.joinAll(parts.skip(k)));
    }
    return path;
  };
}
