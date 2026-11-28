import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutterware/comparison_report.dart';
import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import 'artifact.dart';
import 'causes.dart';
import 'entry_name.dart';
import 'finding_face.dart';
import 'shot_cache.dart';

/// What a pull-request comment needs, as files.
///
/// fw emits, the workflow hosts and posts. A comment on GitHub can only
/// show images by URL, and where those URLs live — an orphan branch, Pages, a
/// bucket — is the repository's business, not this tool's. So the comment is
/// written with `__MOSAIC_URL__` and `__VIEWER_URL__` placeholders, and the
/// fifteen lines of workflow that upload the files substitute them.
class PrReport {
  const PrReport({required this.commentPath, this.mosaicPath});

  final String commentPath;

  /// Absent when nothing looks different — a comment with nothing to show
  /// carries no picture.
  final String? mosaicPath;
}

/// One cell of the mosaic: what to call it, and the two frames.
class _MosaicRow {
  _MosaicRow({
    required this.state,
    required this.name,
    required this.base,
    required this.head,
    this.clusters = const [],
    this.crop,
  });

  /// How many further findings show these same two pictures.
  var alike = 0;

  /// The part of both frames to draw, or null for the whole — see [cropFor].
  final FrameCrop? crop;

  /// The caption's first half, which always survives — the state.
  final String state;

  /// The caption's second half, cut at the end when it will not fit.
  final String name;

  final img.Image? base;
  final img.Image? head;

  /// Burned onto the head frame, in its pixel space.
  final List<DiffRect> clusters;
}

/// Writes `comment.md` and, when anything looks different, `mosaic.png` into
/// [directory].
///
/// The mosaic is one row per finding, base beside head, capped at
/// [mosaicRowCap] — it is the teaser, and the exported page is the artifact.
/// Findings that show the same two pictures are one row saying how many: a
/// screen every flow passes through was drawn once per flow.
///
/// **Only what a picture can show.** A finding that changed what no screenshot
/// sees — events, texts, the tree — is two identical frames, and a mosaic of
/// those reads as a branch that moved screens it did not. Measured on the demo
/// app: a wrapper widget and nothing else drew twelve pairs of them.
PrReport writePrReport({
  required ComparisonArtifact artifact,
  required ShotCache cache,
  required String against,
  required String directory,
  String? head,
}) {
  Directory(directory).createSync(recursive: true);

  var findings = _findings(artifact);
  var names = _Names(findings);
  var rows = <_MosaicRow>[];
  var pictured = <String, _MosaicRow>{};
  // How far past the cap to look for more of the same: reading every frame of
  // a large comparison to count them is not worth what it says.
  for (var finding
      in findings
          .where((finding) => finding.unseen.isEmpty)
          .take(mosaicRowCap * 4)) {
    var picture = _pictureKey(finding, cache: cache);
    if (picture == null) continue;
    if (pictured[picture] case var row?) {
      row.alike++;
      continue;
    }
    if (rows.length == mosaicRowCap) continue;
    if (_row(finding, name: names.caption(finding), cache: cache)
        case var row?) {
      rows.add(pictured[picture] = row);
    }
  }

  String? mosaicPath;
  var mosaic = File(p.join(directory, 'mosaic.png'));
  if (rows.isNotEmpty) {
    mosaic.writeAsBytesSync(_mosaic(rows));
    mosaicPath = mosaic.path;
  } else if (mosaic.existsSync()) {
    // A report directory is reused, and a workflow uploads what it finds in
    // it: the last run's picture would be posted under this run's verdict.
    mosaic.deleteSync();
  }

  var commentPath = p.join(directory, 'comment.md');
  File(commentPath).writeAsStringSync(
    _comment(
      artifact,
      against: against,
      head: head,
      findings: findings,
      names: names,
      hasMosaic: mosaicPath != null,
      pictured: rows.fold(0, (sum, row) => sum + 1 + row.alike),
      mosaicFull: rows.length == mosaicRowCap,
    ),
  );
  return PrReport(commentPath: commentPath, mosaicPath: mosaicPath);
}

/// The comment's first line, and how a workflow finds its own comment again:
/// a run that updates in place greps for this and PATCHes, instead of
/// stacking a new comment per push.
const commentMarker = '<!-- fw-compare -->';

/// The mosaic stops here and the comment says "and N more" — a comment is a
/// teaser, and forty cells of phone frames is a page pretending to be one.
const mosaicRowCap = 20;

/// The table stops here, folded or not: GitHub refuses a comment past 65536
/// characters, and a table that grows a row per finding walks a big
/// comparison straight into that wall — a report that fails to *post* on
/// exactly the runs with the most to say. The page has every row.
const commentRowCap = 100;

/// Both frames scale to this height, so a phone step and a wide desktop
/// preview read as cells of one table rather than a ransom note.
const _rowHeight = 320;
const _pad = 12;
const _titleHeight = 28;

/// The line that says which frame is which, under the caption.
const _labelHeight = 20;

/// Cells are laid out across before they are laid down, and this is how far
/// across they go before wrapping.
///
/// Stacked in one column a teaser got *taller* the more it had to show, which
/// is backwards: fifteen findings came to 332×5580 — narrower than a comment's
/// content column, so no client scaled it down, and the comment became a
/// ribbon nobody reached the end of. Wide enough here for four phone pairs,
/// and still under what a comment renders at.
const _mosaicMaxWidth = 1400;

/// What a clipped caption is replaced by. Three periods rather than `…`,
/// which [_captionFont] has no glyph for and would draw as nothing at all.
const _elision = '...';

final _captionFont = img.arial14;

/// What the comment calls each finding: its name, and what it takes to tell it
/// from another one of the same name.
class _Names {
  _Names(List<_Finding> findings) {
    for (var finding in findings) {
      var (:name, :file) = comparedName(finding.id, label: finding.label);
      _named.update(name, (count) => count + 1, ifAbsent: () => 1);
      _filed.update('$file\n$name', (count) => count + 1, ifAbsent: () => 1);
    }
  }

  final _named = <String, int>{};
  final _filed = <String, int>{};

  /// The table's first column: the name linked to [url], the file under it.
  String cell(_Finding finding, String url) {
    var (:name, :file) = comparedName(finding.id, label: finding.label);
    // Two of one name in one file: the id's own tail is what tells them apart.
    if (_filed['$file\n$name']! > 1) {
      name = '$name (${finding.id.substring(finding.id.indexOf('#') + 1)})';
    }
    var link = '[${_markdown(name)}]($url)';
    return file.isEmpty ? link : '$link<br><sub>${_markdown(file)}</sub>';
  }

  /// The mosaic's: one line, in the letters its font has.
  String caption(_Finding finding) {
    var (:name, :file) = comparedName(finding.id, label: finding.label);
    var drawn =
        mosaicText(name) ??
        mosaicText(finding.id.substring(finding.id.indexOf('#') + 1)) ??
        p.posix.basename(file);
    if (_named[name]! > 1 && file.isNotEmpty) {
      drawn = '${p.posix.basename(file)}: $drawn';
    }
    // A flow is a picture of one of its steps: which one, after its name.
    var step = finding.tab == 'scenarios'
        ? mosaicText(finding.item?.label ?? finding.item?.id ?? '')
        : null;
    return step == null || step.isEmpty ? drawn : '$drawn - $step';
  }
}

/// One finding, whichever half it came from.
class _Finding {
  const _Finding({
    required this.source,
    required this.id,
    this.label,
    required this.tab,
    required this.state,
    this.delta,
    this.step,
    this.item,
    this.frames,
    this.unseen = const [],
  });

  /// The finding as the comparison recorded it.
  final ComparedFinding source;

  final String id;

  /// What the comparison recorded it as being called, for a preview.
  final String? label;

  /// The exported page's tab this finding lives on — the first segment of the
  /// fragment its table row links to.
  final String tab;

  final ComparedState state;

  /// How much of the frame moved, or why a side has none: `0.38% · 2 regions`.
  /// Null for the rest, which [_change] puts in words.
  final String? delta;

  /// The step the third column names and opens.
  final String? step;

  /// The row whose shots and clusters draw, when there is one.
  final ComparedItem? item;

  /// A scenario step's frames, which are files rather than cache keys.
  final ({FrameRef? base, FrameRef? head})? frames;

  /// What a `changed` finding moved on when no picture shows it — see
  /// `unseenChannels`. Empty when the change is on screen.
  final List<String> unseen;

  /// The state as the table names it: `changed`, or `same picture · events`.
  String get stateLabel =>
      unseen.isEmpty ? state.name : 'same picture · ${_channelList(unseen)}';
}

/// `events`, `texts and events`, `tree, texts and events`.
String _channelList(List<String> channels) => channels.length < 2
    ? channels.join()
    : '${channels.sublist(0, channels.length - 1).join(', ')} '
          'and ${channels.last}';

/// Every finding in the order the page lists them: what looks different first,
/// then what has the same picture.
List<_Finding> _findings(ComparisonArtifact artifact) {
  var split = splitFindings(
    rankComparedFindings(
      previews: artifact.previews.items,
      scenarios: artifact.scenarios?.items ?? const [],
    ),
  );
  return [
    for (var finding in [...split.different, ...split.samePicture])
      if (finding.preview case var item?)
        _Finding(
          source: finding,
          id: finding.id,
          label: item.label,
          tab: 'previews',
          state: finding.state,
          delta: _delta(item),
          item: item,
          unseen: unseenChannels(item),
        )
      else
        _flowFinding(finding),
  ];
}

_Finding _flowFinding(ComparedFinding finding) {
  var scenario = finding.scenario!;
  // The scenario's face in the mosaic is one step that has pictures — one row
  // per flow, because one decision in the source should not fill the comment
  // with four near-identical frames.
  var face = scenarioFace(scenario);
  return _Finding(
    source: finding,
    id: scenario.scenario,
    tab: 'scenarios',
    state: scenario.state,
    step: face?.id,
    item: face,
    // A flow whose one change is a new branch has no step to picture it.
    frames: face == null ? branchFace(scenario) : scenario.frames[face.id],
    unseen: scenarioUnseenChannels(scenario),
  );
}

/// The table's third column, linked to [page] where it names a step.
///
/// Never empty where the comparison has something to say: a reader read an
/// empty cell as nothing having changed.
String _change(_Finding finding, List<ChangeCause> causes, String page) {
  // Nothing changed in a side that is not there.
  if (finding.state == ComparedState.added) return 'only on this branch';
  if (finding.state == ComparedState.removed) return 'only on the base';
  if (finding.step case var step?) {
    var others = finding.source.scenario!.items
        .where((item) => isComparedFinding(item.state) && item.id != step)
        .length;
    var link = '[step `$step`]($page/${_component(step)})';
    return others == 0
        ? link
        : '$link and $others more step${others == 1 ? '' : 's'}';
  }
  if (finding.delta case var delta?) return _markdown(delta);
  var branches = finding.source.scenario?.branches.length ?? 0;
  if (branches > 0) return '$branches branch${branches == 1 ? '' : 'es'}';
  if (changeOf(finding.source, causes) case (:var words, :var more)) {
    return more == 0 ? _markdown(words) : '${_markdown(words)}, and $more more';
  }
  var errors = finding.source.scenario?.headErrors;
  return _markdown(_oneLine(errors?.firstOrNull) ?? '');
}

String? _delta(ComparedItem item) {
  var pixels = item.pixels?.diff;
  if (pixels == null || !pixels.changed) return _oneLine(item.note);
  return '${(pixels.fraction * 100).toStringAsFixed(2)}% · '
      '${pixels.clusters.length} region${pixels.clusters.length == 1 ? '' : 's'}';
}

/// A cell's worth of a note.
///
/// A newline inside a markdown table cell **ends the row**, so a compiler
/// error dropped in whole does not merely look untidy: it breaks the table
/// from that row down, and a failing entry's note is exactly where the
/// compiler's diagnostics live. The page has the whole message.
String? _oneLine(String? note) {
  if (note == null) return null;
  var first = note.split('\n').first.trim();
  return first.length < note.trim().length ? '$first …' : first;
}

/// One side of a finding's picture as it is stored: the pixels and their size.
typedef _Pixels = ({Uint8List rgba, int width, int height});

({_Pixels? base, _Pixels? head}) _pixelsOf(
  _Finding finding, {
  required ShotCache cache,
}) {
  _Pixels? read(String? key, FrameRef? ref) {
    if (key != null) {
      var bytes = cache.read(key);
      var record = cache.meta(key);
      if (bytes == null || record == null) return null;
      return (rgba: bytes, width: record.width, height: record.height);
    }
    if (ref != null && ref.isDrawable) {
      var file = File(ref.path);
      if (!file.existsSync()) return null;
      return (
        rgba: file.readAsBytesSync(),
        width: ref.width,
        height: ref.height,
      );
    }
    return null;
  }

  var shots = finding.item?.shots;
  return (
    base: read(shots?.base, finding.frames?.base),
    head: read(shots?.head, finding.frames?.head),
  );
}

/// What two findings with the same two pictures agree on, or null for one with
/// no picture.
String? _pictureKey(_Finding finding, {required ShotCache cache}) {
  var (:base, :head) = _pixelsOf(finding, cache: cache);
  if (base == null && head == null) return null;
  String side(_Pixels? pixels) => pixels == null
      ? '-'
      : '${pixels.width}×${pixels.height} ${sha1.convert(pixels.rgba)}';
  return '${finding.state.name} ${side(base)} ${side(head)}';
}

_MosaicRow? _row(
  _Finding finding, {
  required String name,
  required ShotCache cache,
}) {
  img.Image? decode(_Pixels? pixels) => pixels == null
      ? null
      : _fromRgba(pixels.rgba, pixels.width, pixels.height);

  var pixels = _pixelsOf(finding, cache: cache);
  var base = decode(pixels.base);
  var head = decode(pixels.head);
  if (base == null && head == null) return null;
  var diff = finding.item?.pixels?.diff;
  // Only where both frames are the size the regions were measured in.
  var crop = diff == null ? null : cropFor(diff);
  if (crop != null &&
      [base, head].nonNulls.any(
        (frame) => frame.width != diff!.width || frame.height != diff.height,
      )) {
    crop = null;
  }
  return _MosaicRow(
    state: crop == null ? finding.state.name : '${finding.state.name}, zoomed',
    name: name,
    base: base,
    head: head,
    clusters: diff?.clusters ?? const [],
    crop: crop,
  );
}

img.Image _fromRgba(Uint8List rgba, int width, int height) =>
    img.Image.fromBytes(
      width: width,
      height: height,
      bytes: rgba.buffer,
      bytesOffset: rgba.offsetInBytes,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );

/// One cell once its frames are scaled: what to draw, and how wide it draws.
class _MosaicCell {
  _MosaicCell({required this.row, this.base, this.head});

  final _MosaicRow row;
  final img.Image? base;
  final img.Image? head;

  int get width =>
      (base?.width ?? 0) +
      (head?.width ?? 0) +
      (base != null && head != null ? _pad : 0);
}

Uint8List _mosaic(List<_MosaicRow> rows) {
  var cells = [for (var row in rows) _scale(row)];

  // Cells flow left to right and wrap, each keeping its own width. A uniform
  // grid also cures the ribbon, but every column then has to be as wide as
  // the widest cell — one desktop preview among fourteen phones made a
  // 1396×2004 picture that was two thirds empty.
  var lines = <List<_MosaicCell>>[[]];
  var lineWidth = _pad;
  for (var cell in cells) {
    if (lines.last.isNotEmpty &&
        lineWidth + cell.width + _pad > _mosaicMaxWidth) {
      lines.add([]);
      lineWidth = _pad;
    }
    lines.last.add(cell);
    lineWidth += cell.width + _pad;
  }

  var cellHeight = _titleHeight + _labelHeight + _rowHeight;
  var canvas = img.Image(
    // The widest line rather than [_mosaicMaxWidth]: an all-phone mosaic
    // should not be padded out to a width it does not use, and a lone cell
    // too wide to wrap has to fit anyway.
    width: lines
        .map((line) => line.fold(_pad, (w, cell) => w + cell.width + _pad))
        .reduce(max),
    height: _pad + lines.length * (cellHeight + _pad),
    numChannels: 3,
  );
  img.fill(canvas, color: img.ColorRgb8(250, 250, 250));

  var y = _pad;
  for (var line in lines) {
    var x = _pad;
    for (var cell in line) {
      var alike = cell.row.alike;
      img.drawString(
        canvas,
        mosaicCaption(
          alike == 0 ? cell.row.state : '${cell.row.state} (+$alike alike)',
          cell.row.name,
          cell.width,
        ),
        font: _captionFont,
        x: x,
        y: y,
        color: img.ColorRgb8(40, 40, 40),
      );
      var frameX = x;
      // Named, each over its own frame: a pair says nothing about which side
      // is the branch, and a lone frame nothing about which side has it.
      for (var (side, frame) in [('base', cell.base), ('head', cell.head)]) {
        if (frame == null) continue;
        img.drawString(
          canvas,
          side,
          font: _captionFont,
          x: frameX,
          y: y + _titleHeight,
          color: img.ColorRgb8(110, 110, 110),
        );
        img.compositeImage(
          canvas,
          frame,
          dstX: frameX,
          dstY: y + _titleHeight + _labelHeight,
        );
        frameX += frame.width + _pad;
      }
      x += cell.width + _pad;
    }
    y += cellHeight + _pad;
  }
  return img.encodePng(canvas);
}

/// Both frames to [_rowHeight], with the changed regions boxed on the head.
_MosaicCell _scale(_MosaicRow row) {
  var crop = row.crop;
  img.Image scaled(img.Image frame) {
    if (crop == null) return img.copyResize(frame, height: _rowHeight);
    return img.copyResize(
      img.copyCrop(
        frame,
        x: crop.x,
        y: crop.y,
        width: crop.width,
        height: crop.height,
      ),
      height: _rowHeight,
      // Often a magnification: the default keeps every pixel a hard square.
      interpolation: img.Interpolation.linear,
    );
  }

  var base = row.base == null ? null : scaled(row.base!);
  img.Image? head;
  if (row.head != null) {
    // The clusters are burned in before scaling, in the frame's own pixel
    // space — scaled coordinates drift a pixel per region and a box that
    // misses what it points at is worse than none.
    var full = row.head!.clone();
    for (var rect in row.clusters) {
      img.drawRect(
        full,
        x1: rect.x - 1,
        y1: rect.y - 1,
        x2: rect.x + rect.width + 1,
        y2: rect.y + rect.height + 1,
        color: img.ColorRgb8(255, 160, 0),
        thickness: ((crop?.width ?? full.width) / 300).clamp(1, 4).toDouble(),
      );
    }
    head = scaled(full);
  }
  return _MosaicCell(row: row, base: base, head: head);
}

/// A cell's caption, sized to the cell rather than to the frames under it.
///
/// Drawn unmeasured it ran off the right edge of the canvas and was simply
/// clipped. So the state, a word or two, always survives, and the name is cut
/// at its end: `changed  Order a cold br...`.
@visibleForTesting
String mosaicCaption(String state, String name, int width) {
  var prefix = '$state  ';
  return '$prefix${_elide(name, width - mosaicTextWidth(prefix))}';
}

String _elide(String text, int width) {
  if (mosaicTextWidth(text) <= width) return text;
  var budget = width - mosaicTextWidth(_elision);
  var taken = 0;
  var kept = 0;
  for (var index = 0; index < text.length; index++) {
    var advance =
        _captionFont.characters[text.codeUnitAt(index)]?.xAdvance ?? 0;
    if (taken + advance > budget) break;
    taken += advance;
    kept++;
  }
  return '${text.substring(0, kept).trimRight()}$_elision';
}

/// [text] in the letters [_captionFont] has, or null when it holds letters the
/// font has no stand-in for, where leaving them out would leave half a name.
///
/// The font is ASCII and little else, and `img.drawString` skips what it has
/// no glyph for: an `Écran` was drawn `cran`.
@visibleForTesting
String? mosaicText(String text) {
  var drawn = StringBuffer();
  for (var rune in text.runes) {
    if (_captionFont.characters.containsKey(rune)) {
      drawn.writeCharCode(rune);
      continue;
    }
    if (_standIns[String.fromCharCode(rune)] case var plain?) {
      drawn.write(plain);
      continue;
    }
    if (_isLetter(rune)) return null;
  }
  return drawn.toString();
}

/// Whether leaving [rune] out loses part of a word: the alphabets and the
/// scripts, but not punctuation, symbols, emoji or combining accents.
bool _isLetter(int rune) =>
    (rune >= 0xc0 && rune < 0x300) ||
    (rune >= 0x370 && rune < 0x2000) ||
    (rune >= 0x3040 && rune < 0xd800) ||
    (rune >= 0xf900 && rune < 0xfb00) ||
    rune >= 0x20000;

/// What to draw for a character the font lacks.
final _standIns = () {
  const accented = {
    'a': 'àáâãäåāăą',
    'c': 'çćĉċč',
    'd': 'ďđ',
    'e': 'èéêëēĕėęě',
    'g': 'ĝğġģ',
    'h': 'ĥħ',
    'i': 'ìíîïĩīĭį',
    'j': 'ĵ',
    'k': 'ķ',
    'l': 'ĺļľŀł',
    'n': 'ñńņň',
    'o': 'òóôõöøōŏő',
    'r': 'ŕŗř',
    's': 'śŝşš',
    't': 'ţťŧ',
    'u': 'ùúûüũūŭůűų',
    'w': 'ŵ',
    'y': 'ýÿŷ',
    'z': 'źżž',
  };
  return {
    for (var MapEntry(key: plain, value: letters) in accented.entries)
      for (var rune in letters.runes) ...{
        String.fromCharCode(rune): plain,
        String.fromCharCode(rune).toUpperCase(): plain.toUpperCase(),
      },
    'ß': 'ss',
    'æ': 'ae',
    'Æ': 'AE',
    'œ': 'oe',
    'Œ': 'OE',
    '\u00a0': ' ',
    '·': '-',
    '•': '-',
    '–': '-',
    '—': '-',
    '›': '-',
    '→': '-',
    '~': '-',
    '…': '...',
    '‘': "'",
    '’': "'",
    '`': "'",
    '“': '"',
    '”': '"',
    '«': '"',
    '»': '"',
    '<': '(',
    '>': ')',
    r'\': '/',
    '×': 'x',
  };
}();

/// What [img.drawString] will measure this at — the same rule it uses, down to
/// dropping a character the font has no glyph for.
@visibleForTesting
int mosaicTextWidth(String text) {
  var width = 0;
  for (var unit in text.codeUnits) {
    width += _captionFont.characters[unit]?.xAdvance ?? 0;
  }
  return width;
}

/// A comment is a teaser, and its visible height must not scale with what the
/// comparison found: the heading carries the verdict, the mosaic carries the
/// pictures, and the table — the only part that grows per finding — is folded
/// into a `<details>`. The call to action is the page, so its link is the
/// first line under the heading rather than the last thing before the footer.
String _comment(
  ComparisonArtifact artifact, {
  required String against,
  required String? head,
  required List<_Finding> findings,
  required _Names names,
  required bool hasMosaic,
  required int pictured,
  required bool mosaicFull,
}) {
  var counts = artifact.counts;
  var compared = counts.values.fold(0, (a, b) => a + b);
  var skipped = counts[ComparedState.skipped] ?? 0;
  var elapsed =
      artifact.previews.elapsed +
      (artifact.scenarios?.elapsed ?? Duration.zero);
  // Which packages, when there is more than one to name — a comparison that
  // covered three of a repository's four is a different receipt from one that
  // covered everything, and the row ids alone do not add up to that.
  var packages = {
    ...artifact.previews.packages,
    ...?artifact.scenarios?.packages,
  };
  // The skip clause only when the skip rule answered anything: a cold CI run
  // printing "0 skipped" is noise wearing a number.
  var notCompared = artifact.notCompared;
  var receipt = [
    '$compared entries compared',
    if (packages.length > 1) 'across ${packages.length} packages',
    if (skipped - notCompared.length > 0)
      '${skipped - notCompared.length} skipped',
    if (elapsed > Duration.zero) 'in ${_took(elapsed)}',
  ].join(' · ');

  var buffer = StringBuffer()..writeln(commentMarker);
  // **Before the verdict, because it unmakes it.** A half whose harness would
  // not build leaves no rows, and no rows read as "nothing changed" — the
  // silence a `note` exists to break. The comment used to print that silence
  // as a pass, which is the one thing a pull-request gate must never do.
  var gap = verdictGapOf(
    scenariosNote: artifact.scenarios?.note,
    previewsNote: artifact.previews.note,
    scenarioStates:
        artifact.scenarios?.items.map((item) => item.state) ?? const [],
    previewStates: artifact.previews.items.map((item) => item.state),
    inconclusiveScenarios: artifact.notCompared.length,
    narrowed: artifact.narrowed,
  );
  // Under the heading, whatever it says: a caveat qualifies a clean verdict as
  // much as a red one — "nothing changed" over a tree the base read another
  // way is the sentence a reader most needs the reason for.
  void caveats() {
    for (var caveat in artifact.caveats) {
      buffer.writeln('> $caveat\n');
    }
  }

  // Scenarios that produced no result, named under whichever verdict the rest
  // reached. Not findings — nothing here is a claim about the branch — and
  // never folded into "skipped", which means the skip rule found no reason to
  // look: every one of these was looked at, and what it drew depended on the
  // machine.
  void unsure() {
    if (notCompared.isEmpty) return;
    var count = notCompared.length;
    buffer
      ..writeln(
        '<details><summary>$count scenario${count == 1 ? '' : 's'} not '
        'compared: no result on this machine, which points at the scenario '
        'rather than the branch</summary>\n',
      )
      ..writeln('| scenario | why |')
      ..writeln('|---|---|');
    for (var scenario in notCompared.take(commentRowCap)) {
      var why = _quiet(scenario.inconclusive!.replaceAll('|', r'\|'));
      var (:name, :file) = comparedName(scenario.scenario);
      var where = file.isEmpty ? '' : '<br><sub>${_markdown(file)}</sub>';
      buffer.writeln('| ${_markdown(name)}$where | $why |');
    }
    if (count > commentRowCap) {
      buffer.writeln(
        '\n*…and ${count - commentRowCap} more. The full comparison lists '
        'them all.*',
      );
    }
    buffer.writeln('\n</details>\n');
  }

  var notComparedClause = notCompared.isEmpty
      ? ''
      : ' · ${notCompared.length} not compared';
  if (findings.isEmpty && gap == null) {
    buffer.writeln('### Comparison against `$against`$notComparedClause\n');
    caveats();
    buffer.writeln('Nothing changed: $receipt.\n');
    unsure();
  } else if (findings.isEmpty) {
    buffer.writeln('### Comparison against `$against`: **no verdict**\n');
    caveats();
    buffer
      ..writeln('$gap.\n')
      ..writeln(
        '[**Open the full comparison →**]($viewerUrlPlaceholder) · $receipt\n',
      );
    unsure();
  } else {
    var summary = verdictWords([
      for (var finding in findings)
        (state: finding.state, samePicture: finding.unseen.isNotEmpty),
    ]);
    buffer.writeln(
      '### Comparison against `$against`: **$summary**$notComparedClause\n',
    );
    caveats();
    // Above the link rather than folded away with the table: a reader who
    // stops at the pictures has to know part of the run answered nothing.
    if (gap != null) buffer.writeln('> **No verdict**: $gap.\n');
    buffer.writeln(
      '[**Open the full comparison →**]($viewerUrlPlaceholder) · $receipt\n',
    );
    var different = findings.where((finding) => finding.unseen.isEmpty).length;
    var samePicture = findings.length - different;
    if (samePicture > 0) {
      var nothing = different == 0 ? 'Nothing looks different. ' : '';
      var have = samePicture == 1 ? 'has' : 'have';
      var what = whatDiffers({for (var finding in findings) ...finding.unseen});
      buffer.writeln('$nothing$samePicture $have the same picture. $what\n');
    }
    // What the branch did, before the pictures of where: one change shows up
    // on every screen it touches.
    var causes = sharedCauses(
      rankComparedFindings(
        previews: artifact.previews.items,
        scenarios: artifact.scenarios?.items ?? const [],
      ),
    );
    if (causes.isNotEmpty) {
      buffer.writeln('**Shared changes**\n');
      for (var cause in causes.take(_causesInComment)) {
        buffer.writeln(
          '- ${_markdown(cause.words)} (${cause.findings.length} of '
          '${findings.length})',
        );
      }
      var more = causes.length - _causesInComment;
      if (more > 0) buffer.writeln('- and $more more');
      buffer.writeln();
    }
    if (hasMosaic) {
      // The image is the biggest thing in the comment, so it is also a door:
      // clicking it opens the page rather than the raw PNG.
      buffer.writeln(
        '[![comparison]($mosaicUrlPlaceholder)]($viewerUrlPlaceholder)\n',
      );
    }
    // The summary line says the mosaic is a cap when it is one, which is the
    // whole job the old "…and N more" footnote was doing.
    var shown = hasMosaic && mosaicFull && different > pictured
        ? '${findings.length} findings (the picture shows the first '
              '$mosaicRowCap that look different)'
        : '${findings.length} finding${findings.length == 1 ? '' : 's'}';
    buffer
      ..writeln('<details><summary>$shown</summary>\n')
      ..writeln('| entry | state | change |')
      ..writeln('|---|---|---|');
    for (var finding in findings.take(commentRowCap)) {
      // Every row is a door into the page: the entry opens its finding, and a
      // scenario's Δ opens the very step that moved. The fragment grammar is
      // the viewer's own — `<tab>/<selection>`, escapes spelled out so an
      // id's `#` neither ends the URL nor breaks the markdown.
      var page =
          '$viewerUrlPlaceholder#${finding.tab}/${_component(finding.id)}';
      var entry = names.cell(finding, page);
      buffer.writeln(
        '| $entry | ${finding.stateLabel} | '
        '${_change(finding, causes, page)} |',
      );
    }
    if (findings.length > commentRowCap) {
      buffer.writeln(
        '\n*…and ${findings.length - commentRowCap} more. The full '
        'comparison lists them all.*',
      );
    }
    buffer.writeln('\n</details>\n');
    unsure();
  }
  // The head sha, because this comment gets overwritten in place: it is what
  // tells a reader whether the report still describes the latest push.
  var at = head == null
      ? ''
      : ' @${head.length > 7 ? head.substring(0, 7) : head}';
  // "Computed from git" was the whole sentence, and it was loose: either side
  // may be read back from the cache instead of replayed. What it meant is that
  // nothing is blessed — and that a cached side is one that was a result.
  var host = artifact.host?.summary;
  buffer.writeln(
    '<sub>`fw compare`$at${host == null || host.isEmpty ? '' : ' on $host'}. '
    'Both sides are rendered from git, with no stored baseline. A side read '
    'from the cache had already replayed to a result with the same '
    'inputs.</sub>',
  );
  return buffer.toString();
}

/// The shared changes a comment lists before it counts the rest.
const _causesInComment = 5;

/// [text] as markdown shows it, letter for letter: a widget's name starts with
/// an underscore as often as not.
String _markdown(String text) => _quiet(
  text.replaceAllMapped(RegExp(r'[\\`*_\[\]<>|]'), (match) => '\\${match[0]}'),
);

/// [text] without a mention in it: an `@` from an app's own words would
/// notify whoever has that name on GitHub.
String _quiet(String text) => text.replaceAll('@', '@\u200b');

/// A fragment segment, escaped for the page *and* for markdown:
/// [Uri.encodeComponent] leaves `(` and `)` alone, and an unescaped `)` in a
/// link target ends the link mid-id.
String _component(String value) =>
    Uri.encodeComponent(value).replaceAll('(', '%28').replaceAll(')', '%29');

String _took(Duration elapsed) {
  var ms = elapsed.inMilliseconds;
  if (ms < 1000) return '${ms}ms';
  if (ms < 60000) {
    return '${(ms / 1000).toStringAsFixed(ms >= 10000 ? 0 : 1)}s';
  }
  return '${elapsed.inMinutes}m '
      '${(elapsed.inSeconds % 60).toString().padLeft(2, '0')}s';
}

/// What the workflow substitutes once it has hosted `mosaic.png`.
const mosaicUrlPlaceholder = '__MOSAIC_URL__';

/// What the workflow substitutes once it has hosted the `web/` page.
const viewerUrlPlaceholder = '__VIEWER_URL__';
