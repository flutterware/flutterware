import 'dart:io';
import 'dart:typed_data';

import 'package:flutterware/comparison_report.dart';
import 'package:flutterware_app/src/comparison/artifact.dart';
import 'package:flutterware_app/src/comparison/pr_report.dart';
import 'package:flutterware_app/src/comparison/runner.dart';
import 'package:flutterware_app/src/comparison/shot_cache.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late ShotCache cache;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('fw_pr_report');
    cache = ShotCache(p.join(temp.path, 'shots'));
  });

  tearDown(() => temp.deleteSync(recursive: true));

  void file(String key, int value, {int width = 6, int height = 6}) {
    cache.write(
      key,
      Uint8List(width * height * 4)..fillRange(0, width * height * 4, value),
      ShotRecord(
        format: 'raw',
        width: width,
        height: height,
        entryId: 'demo/card.dart#card',
      ),
    );
  }

  ComparisonResult previews(List<ComparedItem> items) => ComparisonResult(
    baseSha: 'abc',
    headRoot: '/w',
    elapsed: const Duration(milliseconds: 100),
    rendered: items.length,
    items: items,
  );

  // A caveat qualifies a clean verdict as much as a red one: "nothing changed"
  // over trees the base read another way is the one a reader most needs the
  // reason for.
  test('a caveat sits under the heading, whatever the heading says', () {
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews(const []),
        caveats: const ['The base pins Flutter 3.47.0 and this branch 3.48.0.'],
      ),
      cache: cache,
      against: 'origin/master',
      directory: temp.path,
    );
    var comment = File(report.commentPath).readAsStringSync();

    var heading = comment.indexOf('### Comparison against');
    var caveat = comment.indexOf('> The base pins Flutter 3.47.0');
    var verdict = comment.indexOf('Nothing changed');
    expect(heading, isNonNegative);
    expect(caveat, greaterThan(heading));
    expect(verdict, greaterThan(caveat));
  });

  // A consumer's comparison on a saturated runner reported two base-side
  // flakes as the branch's change. A scenario with no result is named — never
  // a finding, never folded into "skipped" — and the verdict stays clean.
  test('a scenario with no result is named, and is not a finding', () {
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews(const []),
        scenarios: ScenarioResults.of(
          items: const [
            ScenarioComparison.notCompared(
              scenario: 'test/save.dart#Save',
              inconclusive:
                  'The base failed once and passed when replayed again: '
                  'an error | dialog.',
            ),
            ScenarioComparison.notRun(
              scenario: 'test/cart.dart#Cart',
              state: ComparedState.skipped,
            ),
            ScenarioComparison(
              scenario: 'test/pay.dart#Pay',
              items: [],
              branches: [],
              state: ComparedState.same,
            ),
          ],
          ran: 2,
          skipped: 1,
          elapsed: Duration.zero,
        ),
      ),
      cache: cache,
      against: 'origin/master',
      directory: temp.path,
    );
    var comment = File(report.commentPath).readAsStringSync();

    expect(
      comment,
      contains('### Comparison against `origin/master` · 1 not compared'),
    );
    expect(
      comment,
      contains('Nothing changed: 3 entries compared · 1 skipped'),
    );
    expect(comment, contains('1 scenario not compared'));
    expect(
      comment,
      contains(
        '| Save<br><sub>test/save.dart</sub> | The base failed once and passed ',
      ),
    );
    expect(comment, contains(r'an error \| dialog.'));
    expect(report.mosaicPath, isNull);
  });

  // A half whose harness would not build leaves no rows, and until this the
  // comment printed that silence as a pass — the one thing a pull-request gate
  // must never do.
  group('a half that produced no verdict', () {
    test('says so instead of "nothing changed"', () {
      var report = writePrReport(
        artifact: ComparisonArtifact(
          previews: previews(const []),
          scenarios: ScenarioResults.of(
            items: const [],
            ran: 0,
            skipped: 0,
            elapsed: Duration.zero,
            note: 'notes: the harness does not compile',
          ),
        ),
        cache: cache,
        against: 'origin/master',
        directory: temp.path,
      );
      var comment = File(report.commentPath).readAsStringSync();

      expect(comment, contains('no verdict'));
      expect(comment, contains('the harness does not compile'));
      expect(comment, isNot(contains('Nothing changed')));
    });

    test('says so above the findings when there are some', () {
      var report = writePrReport(
        artifact: ComparisonArtifact(
          previews: ComparisonResult(
            baseSha: 'abc',
            headRoot: '/w',
            elapsed: Duration.zero,
            rendered: 1,
            items: const [
              ComparedItem(id: 'app/a#b', state: ComparedState.changed),
            ],
            packages: const ['app'],
            note: 'ops: the catalog does not compile',
          ),
        ),
        cache: cache,
        against: 'origin/master',
        directory: temp.path,
      );
      var comment = File(report.commentPath).readAsStringSync();

      expect(comment, contains('**No verdict**'));
      expect(
        comment.indexOf('No verdict'),
        lessThan(comment.indexOf('Open the full comparison')),
      );
    });
  });

  test('the receipt names how many packages were covered', () {
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: ComparisonResult(
          baseSha: 'abc',
          headRoot: '/w',
          elapsed: Duration.zero,
          rendered: 0,
          items: const [ComparedItem(id: 'app/a#b', state: ComparedState.same)],
          packages: const ['app', 'packages/ops'],
        ),
      ),
      cache: cache,
      against: 'origin/master',
      directory: temp.path,
    );

    expect(
      File(report.commentPath).readAsStringSync(),
      contains('across 2 packages'),
    );
  });

  // A newline inside a markdown table cell ends the row, so a compiler error
  // dropped in whole breaks the table from there down — and a failing entry's
  // note is exactly where the compiler's diagnostics live.
  test('a multi-line note is one line in the table', () {
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews(const [
          ComparedItem(
            id: 'a#b',
            state: ComparedState.failed,
            note: 'lib/a.dart:13:28: Error: not found\nWidget a() => B();\n   ^^^',
          ),
        ]),
      ),
      cache: cache,
      against: 'origin/master',
      directory: temp.path,
    );
    var comment = File(report.commentPath).readAsStringSync();
    var row = comment
        .split('\n')
        .firstWhere((line) => line.contains('a%23b') && line.startsWith('|'));

    expect(row, contains('Error: not found …'));
    expect(row, isNot(contains('Widget a()')));
    expect(row.trim(), endsWith('|'));
  });

  // A run that took three times its usual length on a runner with no GPU was
  // indistinguishable, in its comment, from one on a quiet machine.
  test('the footer says what machine it ran on', () {
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews(const []),
        host: const ComparisonHost(
          os: 'linux',
          cpus: 8,
          rasterizer: 'impeller-vulkan',
        ),
      ),
      cache: cache,
      against: 'master',
      directory: p.join(temp.path, 'host'),
    );

    expect(
      File(report.commentPath).readAsStringSync(),
      contains('on linux · 8 CPUs · impeller-vulkan.'),
    );
  });

  test('a clean comparison is a short comment and no mosaic', () {
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews(const [
          ComparedItem(id: 'demo/a.dart#a', state: ComparedState.same),
          ComparedItem(id: 'demo/b.dart#b', state: ComparedState.skipped),
        ]),
      ),
      cache: cache,
      against: 'master',
      directory: p.join(temp.path, 'report'),
    );

    expect(report.mosaicPath, isNull);
    var comment = File(report.commentPath).readAsStringSync();
    expect(comment, contains('Nothing changed'));
    expect(comment, contains('2 entries compared'));
    expect(comment, isNot(contains(mosaicUrlPlaceholder)));
  });

  test('findings become a table, a mosaic and placeholder links', () {
    file('k-base', 40);
    file('k-head', 200);
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews([
          ComparedItem(
            id: 'demo/card.dart#card',
            state: ComparedState.changed,
            pixels: PixelChannel(
              PixelDiff(
                width: 6,
                height: 6,
                changedPixels: 36,
                comparedPixels: 36,
                sizeChanged: false,
                clusters: const [
                  DiffRect(x: 0, y: 0, width: 6, height: 6, pixels: 36),
                ],
              ),
            ),
            shots: (base: 'k-base', head: 'k-head'),
          ),
        ]),
      ),
      cache: cache,
      against: 'master',
      head: 'abc123def4567890',
      directory: p.join(temp.path, 'report'),
    );

    var comment = File(report.commentPath).readAsStringSync();
    // The marker is how a workflow finds its own comment to update, and the
    // head sha is how a reader tells an updated comment from a stale one.
    expect(comment, startsWith('$commentMarker\n'));
    expect(comment, contains('`fw compare` @abc123d.'));
    expect(comment, contains('against `master`: **1 changed**'));
    // The entry cell is a door into the page, aimed by the viewer's own
    // fragment grammar — the id's `/` and `#` spelled as escapes so they
    // survive both the URL and the markdown.
    expect(
      comment,
      contains(
        '| [card]'
        '($viewerUrlPlaceholder#previews/demo%2Fcard.dart%23card)'
        '<br><sub>demo/card.dart</sub> | changed |',
      ),
    );
    expect(comment, contains('100.00% · 1 region'));
    expect(comment, contains(mosaicUrlPlaceholder));
    expect(comment, contains(viewerUrlPlaceholder));

    // The comment is a teaser: the page link is the first line under the
    // heading, above the mosaic, and the table — the only part that grows per
    // finding — is folded shut.
    expect(
      comment.indexOf(viewerUrlPlaceholder),
      lessThan(comment.indexOf(mosaicUrlPlaceholder)),
    );
    // The image itself is a door to the page, not to the raw PNG.
    expect(
      comment,
      contains('[![comparison]($mosaicUrlPlaceholder)]($viewerUrlPlaceholder)'),
    );
    expect(comment, contains('<details><summary>1 finding</summary>'));
    expect(
      comment.indexOf('<details>'),
      lessThan(comment.indexOf('| entry |')),
    );
    expect(comment, contains('</details>'));

    var mosaic = img.decodePng(File(report.mosaicPath!).readAsBytesSync())!;
    expect(mosaic.width, greaterThan(0));

    // `base` and `head` are written between the caption and the frames, one
    // over each.
    var written = [
      for (var y = 40; y < 56; y++)
        for (var x = 0; x < mosaic.width; x++)
          if (mosaic.getPixel(x, y).r < 160) x,
    ];
    expect(written.where((x) => x < mosaic.width / 2), isNotEmpty);
    expect(written.where((x) => x > mosaic.width / 2), isNotEmpty);
  });

  test('a page is a row linking the pages tab, with its picture', () {
    file('p-base', 40);
    file('p-head', 200);
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews(const []),
        pages: previews([
          ComparedItem(
            id: 'site/home@phone',
            label: 'Site · Home · phone',
            state: ComparedState.changed,
            texts: const TextChannel(added: ['New'], removed: ['Old']),
            pixels: PixelChannel(
              PixelDiff(
                width: 6,
                height: 6,
                changedPixels: 36,
                comparedPixels: 36,
                sizeChanged: false,
                clusters: const [
                  DiffRect(x: 0, y: 0, width: 6, height: 6, pixels: 36),
                ],
              ),
            ),
            shots: (base: 'p-base', head: 'p-head'),
          ),
          const ComparedItem(
            id: 'site/broken@phone',
            label: 'Site · Broken · phone',
            state: ComparedState.failed,
            note: 'answered 500: The menu is unavailable.',
          ),
        ]),
      ),
      cache: cache,
      against: 'main',
      directory: p.join(temp.path, 'report'),
    );

    var comment = File(report.commentPath).readAsStringSync();
    expect(comment, contains('**1 failed · 1 changed**'));
    expect(
      comment,
      contains(
        '| [Site · Home · phone]'
        '($viewerUrlPlaceholder#pages/site%2Fhome%40phone) | changed | '
        '100.00% · 1 region |',
      ),
    );
    expect(
      comment,
      contains('| failed | answered 500: The menu is unavailable. |'),
    );
    expect(report.mosaicPath, isNotNull);
  });

  test('a pages command that never served is no verdict', () {
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews(const []),
        pages: ComparisonResult(
          baseSha: 'abc',
          headRoot: '/w',
          elapsed: Duration.zero,
          rendered: 0,
          items: const [],
          note: 'server: `dart run tool/pages_server.dart` exited with code 1',
        ),
      ),
      cache: cache,
      against: 'main',
      directory: temp.path,
    );
    var comment = File(report.commentPath).readAsStringSync();
    expect(comment, contains('**no verdict**'));
    expect(comment, contains('the pages half produced no verdict'));
  });

  // To somebody skimming a pull request for visual changes, "1 changed" is a
  // screen that moved. One whose frames are identical has to say what moved
  // instead, in the comment rather than one click away in the viewer.
  group('a change no picture shows', () {
    const logged = EventChannel(
      added: ['log order token 9e2b7a06cd'],
      removed: ['log order token 3c8f1d4fab'],
    );
    PixelChannel moved() => PixelChannel(
      PixelDiff(
        width: 6,
        height: 6,
        changedPixels: 36,
        comparedPixels: 36,
        sizeChanged: false,
        clusters: const [],
      ),
    );

    String comment(ComparisonArtifact artifact) => File(
      writePrReport(
        artifact: artifact,
        cache: cache,
        against: 'master',
        directory: p.join(temp.path, 'report'),
      ).commentPath,
    ).readAsStringSync();

    test('names what moved, in the heading and in the table', () {
      var text = comment(
        ComparisonArtifact(
          previews: previews(const [
            ComparedItem(
              id: 'demo/receipt.dart#receipt',
              state: ComparedState.changed,
              events: logged,
            ),
          ]),
        ),
      );

      expect(text, contains('against `master`: **1 same picture**'));
      expect(
        text,
        contains(
          'Nothing looks different. 1 has the same picture. '
          'Only the events differ.',
        ),
      );
      expect(text, contains('| same picture · events |'));
    });

    test(
      'counts apart the ones that moved off screen, and lists them last',
      () {
        var text = comment(
          ComparisonArtifact(
            previews: previews([
              ComparedItem(
                id: 'demo/card.dart#card',
                state: ComparedState.changed,
                pixels: moved(),
                events: logged,
              ),
              const ComparedItem(
                id: 'demo/receipt.dart#receipt',
                state: ComparedState.changed,
                events: logged,
              ),
              const ComparedItem(
                id: 'demo/label.dart#label',
                state: ComparedState.changed,
                texts: TextChannel(added: ['Pay'], removed: ['Buy']),
                events: logged,
              ),
            ]),
          ),
        );

        expect(
          text,
          contains('against `master`: **1 changed · 2 same picture**'),
        );
        expect(
          text,
          contains(
            '2 have the same picture. Only the text and the events differ.',
          ),
        );
        // A screen that moved reads as one, whatever else it did, and leads.
        expect(
          text,
          contains(
            'demo%2Fcard.dart%23card)<br><sub>demo/card.dart</sub> | changed |',
          ),
        );
        expect(text, contains('| same picture · texts and events |'));
        expect(
          text.indexOf('demo%2Fcard.dart%23card'),
          lessThan(text.indexOf('demo%2Flabel.dart%23label')),
        );
      },
    );

    test('names a flow by what its steps moved on', () {
      ScenarioComparison flow(String name, List<ComparedItem> steps) =>
          ScenarioComparison(
            scenario: 'test/shop_test.dart#$name',
            state: ComparedState.changed,
            items: steps,
            branches: const [],
            frames: const {},
          );
      var text = comment(
        ComparisonArtifact(
          previews: previews(const []),
          scenarios: ScenarioResults.of(
            ran: 2,
            skipped: 0,
            elapsed: const Duration(seconds: 1),
            items: [
              flow('Quiet', const [
                ComparedItem(id: 'Home', state: ComparedState.same),
                ComparedItem(
                  id: 'Receipt',
                  state: ComparedState.changed,
                  events: logged,
                ),
              ]),
              flow('Moved', [
                const ComparedItem(
                  id: 'Home',
                  state: ComparedState.changed,
                  events: logged,
                ),
                ComparedItem(
                  id: 'Cart',
                  state: ComparedState.changed,
                  pixels: moved(),
                ),
              ]),
            ],
          ),
        ),
      );

      expect(text, contains('**1 changed · 1 same picture**'));
      expect(
        text,
        contains(
          r'shop_test.dart%23Quiet)<br><sub>test/shop\_test.dart</sub> '
          '| same picture · events |',
        ),
      );
      expect(
        text,
        contains(
          r'shop_test.dart%23Moved)<br><sub>test/shop\_test.dart</sub> '
          '| changed |',
        ),
      );
    });

    test('says nothing extra when every change is on screen', () {
      var text = comment(
        ComparisonArtifact(
          previews: previews([
            ComparedItem(
              id: 'demo/card.dart#card',
              state: ComparedState.changed,
              pixels: moved(),
            ),
          ]),
        ),
      );

      expect(text, contains('against `master`: **1 changed**'));
      expect(text, isNot(contains('same picture')));
    });
  });

  test('findings with the same pictures are one cell, and say how many', () {
    for (var key in ['a-base', 'b-base']) {
      file(key, 40, width: 300, height: 650);
    }
    for (var key in ['a-head', 'b-head']) {
      file(key, 200, width: 300, height: 650);
    }
    img.Image mosaicOf(List<String> names) {
      var report = writePrReport(
        artifact: ComparisonArtifact(
          previews: previews([
            for (var name in names)
              ComparedItem(
                id: 'demo/$name.dart#$name',
                state: ComparedState.changed,
                shots: (base: '$name-base', head: '$name-head'),
              ),
          ]),
        ),
        cache: cache,
        against: 'master',
        directory: p.join(temp.path, 'report${names.length}'),
      );
      return img.decodePng(File(report.mosaicPath!).readAsBytesSync())!;
    }

    var one = mosaicOf(['a']);
    var two = mosaicOf(['a', 'b']);

    expect(two.width, one.width);
    expect(two.height, one.height);
  });

  test('a change several findings share is said in the comment', () {
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews([
          for (var name in ['menu', 'cart'])
            ComparedItem(
              id: 'demo/$name.dart#$name',
              state: ComparedState.changed,
              tree: const TreeChannel(
                TreeDiff([
                  TreeDelta(
                    kind: TreeDeltaKind.changed,
                    path: 'App › Screen',
                    property: 'wrapper',
                    head: '_Frame',
                  ),
                ]),
              ),
            ),
        ]),
      ),
      cache: cache,
      against: 'master',
      directory: p.join(temp.path, 'report'),
    );

    var comment = File(report.commentPath).readAsStringSync();
    expect(comment, contains('**Shared changes**'));
    expect(comment, contains(r'- \_Frame put around a widget (2 of 2)'));
  });

  test('a long text changed near its end is said where it changed', () {
    const text =
        'Your order is ready at the counter, and we will keep it warm for you.';
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews([
          for (var name in ['menu', 'cart'])
            ComparedItem(
              id: 'demo/$name.dart#$name',
              state: ComparedState.changed,
              texts: TextChannel(
                added: [text.replaceFirst('for you', 'for an hour')],
                removed: const [text],
              ),
            ),
        ]),
      ),
      cache: cache,
      against: 'master',
      directory: p.join(temp.path, 'report'),
    );

    const change =
        '“… counter, and we will keep it warm for you.” changed to '
        '“… counter, and we will keep it warm for an hour.”';
    var comment = File(report.commentPath).readAsStringSync();
    expect(comment, contains('- $change (2 of 2)'));
    expect(comment, contains('| $change |'));
  });

  test('the folded summary says when the mosaic is a cap', () {
    var items = <ComparedItem>[];
    for (var index = 0; index < mosaicRowCap + 4; index++) {
      file('base$index', index);
      file('head$index', 180 + index);
      items.add(
        ComparedItem(
          id: 'demo/card$index.dart#card',
          state: ComparedState.changed,
          shots: (base: 'base$index', head: 'head$index'),
        ),
      );
    }
    var report = writePrReport(
      artifact: ComparisonArtifact(previews: previews(items)),
      cache: cache,
      against: 'master',
      directory: p.join(temp.path, 'report'),
    );

    var comment = File(report.commentPath).readAsStringSync();
    expect(
      comment,
      contains(
        '<summary>${mosaicRowCap + 4} findings '
        '(the picture shows the first $mosaicRowCap that look '
        'different)</summary>',
      ),
    );
    // Folded, but complete: every finding is a table row.
    expect('| changed |'.allMatches(comment).length, mosaicRowCap + 4);
  });

  test('the table stops at commentRowCap, so the comment always posts', () {
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews([
          for (var index = 0; index < commentRowCap + 4; index++)
            ComparedItem(
              id: 'demo/entry$index.dart#entry',
              state: ComparedState.changed,
            ),
        ]),
      ),
      cache: cache,
      against: 'master',
      directory: p.join(temp.path, 'report'),
    );

    // No shots anywhere, so there is no mosaic to draw — the cap is about
    // the table alone.
    expect(report.mosaicPath, isNull);
    var comment = File(report.commentPath).readAsStringSync();
    expect('| changed |'.allMatches(comment).length, commentRowCap);
    expect(
      comment,
      contains('…and 4 more. The full comparison lists them all.'),
    );
  });

  test('the mosaic magnifies a change too small to read whole', () {
    const size = 1000;
    Uint8List frame({required bool block}) {
      var bytes = Uint8List(size * size * 4)
        ..fillRange(0, size * size * 4, 200);
      if (!block) return bytes;
      for (var y = 500; y < 540; y++) {
        for (var x = 500; x < 540; x++) {
          bytes.setRange((y * size + x) * 4, (y * size + x) * 4 + 3, [0, 0, 0]);
        }
      }
      return bytes;
    }

    for (var (key, block) in [('plain', false), ('blocked', true)]) {
      cache.write(
        key,
        frame(block: block),
        ShotRecord(format: 'raw', width: size, height: size, entryId: 'a'),
      );
    }
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews([
          ComparedItem(
            id: 'demo/card.dart#card',
            state: ComparedState.changed,
            pixels: PixelChannel(
              PixelDiff(
                width: size,
                height: size,
                changedPixels: 1600,
                comparedPixels: size * size,
                sizeChanged: false,
                clusters: const [
                  DiffRect(x: 500, y: 500, width: 40, height: 40, pixels: 1600),
                ],
              ),
            ),
            shots: (base: 'plain', head: 'blocked'),
          ),
        ]),
      ),
      cache: cache,
      against: 'master',
      directory: p.join(temp.path, 'report'),
    );

    var mosaic = img.decodePng(File(report.mosaicPath!).readAsBytesSync())!;
    var black = 0;
    for (var pixel in mosaic) {
      if (pixel.r < 60 && pixel.g < 60 && pixel.b < 60) black++;
    }
    // Forty pixels square drawn whole at this height is about 160 of them, and
    // the caption adds a few hundred.
    expect(black, greaterThan(1500));
  });

  test('a change no picture shows is left out of the mosaic', () {
    file('same-frame', 40);
    var directory = p.join(temp.path, 'report');
    // A picture left by the last run, as a reused report directory holds one.
    File(p.join(directory, 'mosaic.png'))
      ..createSync(recursive: true)
      ..writeAsStringSync('old');

    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews(const [
          ComparedItem(
            id: 'demo/label.dart#label',
            state: ComparedState.changed,
            texts: TextChannel(added: ['Pay'], removed: ['Buy']),
            shots: (base: 'same-frame', head: 'same-frame'),
          ),
        ]),
      ),
      cache: cache,
      against: 'master',
      directory: directory,
    );

    expect(report.mosaicPath, isNull);
    expect(File(p.join(directory, 'mosaic.png')).existsSync(), isFalse);
    expect(
      File(report.commentPath).readAsStringSync(),
      isNot(contains(mosaicUrlPlaceholder)),
    );
  });

  test('the mosaic leads with what moved on screen, whatever the cap', () {
    file('pixels-base', 40);
    file('pixels-head', 200);
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews([
          // Ranked ahead by name, and not one of them changed a pixel — their
          // frames are not even in the cache, so a mosaic spent on them draws
          // nothing at all.
          for (var index = 0; index < mosaicRowCap; index++)
            ComparedItem(
              id: 'a/entry$index.dart#entry',
              state: ComparedState.changed,
              texts: const TextChannel(added: ['Pay'], removed: ['Buy']),
              shots: (base: 'gone-base$index', head: 'gone-head$index'),
            ),
          ComparedItem(
            id: 'z/card.dart#card',
            state: ComparedState.changed,
            pixels: PixelChannel(
              PixelDiff(
                width: 6,
                height: 6,
                changedPixels: 36,
                comparedPixels: 36,
                sizeChanged: false,
                clusters: const [],
              ),
            ),
            shots: (base: 'pixels-base', head: 'pixels-head'),
          ),
        ]),
      ),
      cache: cache,
      against: 'master',
      directory: p.join(temp.path, 'report'),
    );

    expect(report.mosaicPath, isNotNull);
  });

  test('a scenario is pictured at a step whose pixels moved', () {
    var framePath = p.join(temp.path, 'frame.raw');
    File(framePath)
        .writeAsBytesSync(Uint8List(4 * 4 * 4)..fillRange(0, 4 * 4 * 4, 120));
    var frame = FrameRef(path: framePath, width: 4, height: 4);
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews(const []),
        scenarios: ScenarioResults.of(
          ran: 1,
          skipped: 0,
          elapsed: const Duration(seconds: 1),
          items: [
            ScenarioComparison(
              scenario: 'test/shop.dart#Checkout',
              state: ComparedState.changed,
              items: [
                const ComparedItem(
                  id: 'Cart',
                  state: ComparedState.changed,
                  texts: TextChannel(added: ['Pay'], removed: ['Buy']),
                ),
                ComparedItem(
                  id: 'Pay',
                  state: ComparedState.changed,
                  pixels: PixelChannel(
                    PixelDiff(
                      width: 4,
                      height: 4,
                      changedPixels: 16,
                      comparedPixels: 16,
                      sizeChanged: false,
                      clusters: const [],
                    ),
                  ),
                ),
              ],
              branches: const [],
              frames: {
                'Cart': (base: frame, head: frame),
                'Pay': (base: frame, head: frame),
              },
            ),
          ],
        ),
      ),
      cache: cache,
      against: 'develop',
      directory: p.join(temp.path, 'report'),
    );

    var comment = File(report.commentPath).readAsStringSync();
    expect(comment, contains('[step `Pay`]'));
    expect(comment, isNot(contains('[step `Cart`]')));
    // One step is named, and the row says there are others.
    expect(comment, contains('/Pay) and 1 more step |'));
  });

  test("a scenario's face in the mosaic is its worst step with frames", () {
    var framePath = p.join(temp.path, 'pay.raw');
    File(framePath)
        .writeAsBytesSync(Uint8List(4 * 4 * 4)..fillRange(0, 4 * 4 * 4, 120));
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews(const []),
        scenarios: ScenarioResults.of(
          ran: 1,
          skipped: 0,
          elapsed: const Duration(seconds: 1),
          items: [
            ScenarioComparison(
              scenario: 'test/shop.dart#Checkout',
              state: ComparedState.changed,
              items: const [
                ComparedItem(id: 'guest › Pay', state: ComparedState.changed),
              ],
              branches: const [],
              frames: {
                'guest › Pay': (
                  base: null,
                  head: FrameRef(path: framePath, width: 4, height: 4),
                ),
              },
            ),
          ],
        ),
      ),
      cache: cache,
      against: 'develop',
      directory: p.join(temp.path, 'report'),
    );

    var comment = File(report.commentPath).readAsStringSync();
    expect(
      comment,
      contains(
        '| [Checkout]'
        '($viewerUrlPlaceholder#scenarios/test%2Fshop.dart%23Checkout)'
        '<br><sub>test/shop.dart</sub> | changed |',
      ),
    );
    // And the Δ cell opens the very step that moved.
    expect(
      comment,
      contains(
        '[step `guest › Pay`]'
        '($viewerUrlPlaceholder#scenarios/test%2Fshop.dart%23Checkout/'
        'guest%20%E2%80%BA%20Pay)',
      ),
    );
    expect(report.mosaicPath, isNotNull);
  });

  group('the mosaic lays its cells across before it lays them down', () {
    /// Phone-shaped, and [wideIndex] desktop-shaped — a mix is the case that
    /// decides the layout, not one shape repeated.
    img.Image mosaicOf(int findings, {int wideIndex = -1}) {
      var items = <ComparedItem>[];
      for (var index = 0; index < findings; index++) {
        var wide = index == wideIndex;
        var width = wide ? 1280 : 300;
        var height = wide ? 800 : 650;
        // Each its own picture: two findings with the same pictures are one
        // cell.
        file('base$index', index, width: width, height: height);
        file('head$index', 200 + index, width: width, height: height);
        items.add(
          ComparedItem(
            id: 'demo/card$index.dart#card',
            state: ComparedState.changed,
            shots: (base: 'base$index', head: 'head$index'),
          ),
        );
      }
      var report = writePrReport(
        artifact: ComparisonArtifact(previews: previews(items)),
        cache: cache,
        against: 'master',
        directory: p.join(temp.path, 'report$findings$wideIndex'),
      );
      return img.decodePng(File(report.mosaicPath!).readAsBytesSync())!;
    }

    test('so more findings make it wider, not taller', () {
      var one = mosaicOf(1);
      var fifteen = mosaicOf(15);

      // Stacked in one column, fifteen findings were fifteen times as tall as
      // one and no wider — a ribbon narrower than a comment's content column,
      // so no client scaled it and nobody read past the third row.
      expect(fifteen.width, greaterThan(one.width));
      expect(fifteen.height, lessThan(one.height * 15));
      // And it stops growing sideways rather than running off the other way.
      expect(fifteen.width, lessThanOrEqualTo(1400));
    });

    test('and one desktop entry does not collapse it back to a column', () {
      var fifteen = mosaicOf(15, wideIndex: 14);

      // A desktop pair is 1036px at full height, which leaves room for one
      // column — so everything shrinks together until two fit. Without that
      // this came back 1060 × 5412, which is the ribbon again.
      expect(fifteen.width, lessThanOrEqualTo(1400));
      // Wider than a single cell can be, so there is more than one column.
      expect(fifteen.width, greaterThan(700));
      expect(fifteen.height, lessThan(3000));
    });
  });

  group('a mosaic caption', () {
    test('is left alone when it fits its cell', () {
      expect(mosaicCaption('added', 'Empty cart', 400), 'added  Empty cart');
    });

    test('cuts the name at its end, where the state and the start stay', () {
      var caption = mosaicCaption(
        'changed',
        'Order a cold brew on a laptop, then pay for it at the counter',
        200,
      );

      expect(mosaicTextWidth(caption), lessThanOrEqualTo(200));
      expect(caption, startsWith('changed  Order a cold'));
      expect(caption, endsWith('...'));
    });

    test('writes a name in the letters the font has', () {
      expect(mosaicText('Écran d’accueil · thème'), "Ecran d'accueil - theme");
      expect(mosaicText('Paid 🎉'), 'Paid ');
      // Leaving letters out would leave half a name.
      expect(mosaicText('Корзина'), isNull);
    });
  });

  test('the change column says something on every row', () {
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews(const [
          ComparedItem(id: 'demo/a.dart#new', state: ComparedState.added),
          ComparedItem(id: 'demo/a.dart#gone', state: ComparedState.removed),
          ComparedItem(
            id: 'demo/a.dart#label',
            state: ComparedState.changed,
            texts: TextChannel(added: ['Pay'], removed: ['Buy']),
            events: EventChannel(added: ['analytics opened'], removed: []),
          ),
          ComparedItem(
            id: 'demo/a.dart#broken',
            state: ComparedState.broke,
            note: 'Expected a | here',
          ),
        ]),
      ),
      cache: cache,
      against: 'master',
      directory: p.join(temp.path, 'report'),
    );
    var rows = {
      for (var line in File(report.commentPath).readAsLinesSync())
        if (line.startsWith('| ['))
          line.substring(3, line.indexOf(']')): line.split(' | ').last,
    };

    expect(rows, {
      'new': 'only on this branch |',
      'gone': 'only on the base |',
      'label': '“Buy” changed to “Pay”, and 1 more |',
      'broken': r'Expected a \| here |',
    });
  });

  test('the comment names entries as the page does, and tells twins apart', () {
    var report = writePrReport(
      artifact: ComparisonArtifact(
        previews: previews(const [
          ComparedItem(
            id: 'demo/shop.dart#shopCart',
            label: '@cart | full',
            state: ComparedState.added,
          ),
          ComparedItem(
            id: 'demo/card.dart#card',
            label: 'Card',
            state: ComparedState.added,
          ),
          ComparedItem(
            id: 'demo/card.dart#card#1',
            label: 'Card',
            state: ComparedState.added,
          ),
        ]),
      ),
      cache: cache,
      against: 'master',
      directory: p.join(temp.path, 'report'),
    );
    var comment = File(report.commentPath).readAsStringSync();

    // Neither a column of the table nor a mention of whoever is `@cart`.
    expect(comment, contains('[@\u200bcart \\| full]('));
    expect(comment, contains('<br><sub>demo/shop.dart</sub>'));
    expect(comment, contains('[Card (card)]('));
    expect(comment, contains('[Card (card#1)]('));
  });
}
