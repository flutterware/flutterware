/// The second pass: an app's captures, composed onto the canvas a store takes.
///
/// A program in its own right, run in a `flutter_tester` the tool spawned, with
/// the project's own frame compiled into it. It renders nothing of the app —
/// pass one already did that — so what happens here is a `pumpWidget` over a
/// decoded PNG and a capture of the result.
///
/// Kept apart from the capture pass on purpose, and the reason is a loop rather
/// than a layer: **changing a headline or a background must not re-run the
/// app.** The captures are on disk, this reads them, and a recompose is
/// seconds where a re-run is a minute.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:test_api/backend.dart' show Runtime, SuitePlatform;
// ignore: implementation_imports
import 'package:test_api/src/backend/declarer.dart';
// ignore: implementation_imports
import 'package:test_api/src/backend/suite.dart';
// ignore: implementation_imports
import 'package:test_api/src/backend/test.dart' as backend;

import '../devices.dart';
import '../gpu_submissions.dart';
import '../plugins/store.dart';
import '../real_work/tracker.dart';
import '../scenarios/asset_bundle.dart';
import '../scenarios/fonts.dart';
import '../scenarios/real_work.dart';
import '../scenarios/run_args.dart';
import '../scenarios/settle.dart';
import '../scenarios/staging.dart';
import 'frame.dart';

/// Serves compose requests until the host stops asking.
///
/// The generated entrypoint calls this with the project's frame — one function,
/// because a frame is handed [StoreShot.canvas] and [StoreShot.device] and a
/// widget branching on its input is what a widget is.
void runStoreFrameHarness(StoreFrame Function(StoreShot shot) build) {
  // Guarded for the reason the other two harnesses are: an async error leaking
  // after a compose completes reaches `tester_main.cc`'s unhandled handler,
  // which kills the process — and a shared harness dying because one frame
  // threw is the one outcome this may never have.
  unawaited(
    runZonedGuarded(() => _serve(build), (error, stack) {
      stderr.writeln('[store] uncaught: $error\n$stack');
    }),
  );
}

Future<void> _serve(StoreFrame Function(StoreShot shot) build) async {
  // The binding first: loading a font goes through the messenger `rootBundle`
  // reaches for, and that is the binding's.
  TestWidgetsFlutterBinding.ensureInitialized();
  var fonts = await loadScenarioFonts();

  developer.registerExtension('ext.flutterware.store.compose', (_, args) async {
    try {
      return developer.ServiceExtensionResponse.result(
        jsonEncode(
          await composeStoreFrames(build, manifest: args['manifest']!),
        ),
      );
    } catch (error, stack) {
      return developer.ServiceExtensionResponse.result(
        jsonEncode({'error': '$error', 'stack': '$stack'}),
      );
    }
  });

  // The engine keeps the process alive; the timer keeps the isolate from ever
  // reading as idle between host calls.
  Timer.periodic(const Duration(days: 1), (_) {});
  print('flutterware store frames harness ready — fonts: ${fonts.join(', ')}');
}

/// One compose job, as the host writes it into the manifest.
///
/// A file rather than flat arguments because a set is tens of jobs each
/// carrying nine fields, and a service-extension call takes a map of strings.
class _Job {
  _Job(Map<String, Object?> json)
    : image = json['image'] as String?,
      set = [
        for (var it in json['set'] as List? ?? const [])
          it == null ? null : '$it',
      ],
      out = json['out']! as String,
      slug = json['slug']! as String,
      index = json['index']! as int,
      total = json['total']! as int,
      locale = json['locale'] as String? ?? 'en',
      device = json['device']! as String,
      canvasWidth = json['canvasWidth']! as int,
      canvasHeight = json['canvasHeight']! as int,
      canvasRatio = (json['canvasRatio']! as num).toDouble(),
      statusBrightness = _brightness(json['statusBrightness']),
      navBrightness = _brightness(json['navBrightness']);

  /// The names `SystemUiOverlayStyle` uses, as a scenario recorded them.
  /// Absent — an app that declared no style — is dark icons, for a light app.
  static Brightness _brightness(Object? name) =>
      name == 'light' ? Brightness.light : Brightness.dark;

  /// The capture to compose, or null for a slide, which has none.
  final String? image;

  /// Every image of the set, in order — see [StoreShot.set]. Null where the
  /// set has a slide.
  final List<String?> set;

  final String out;
  final String slug;
  final int index;
  final int total;
  final String locale;
  final String device;
  final int canvasWidth;
  final int canvasHeight;
  final double canvasRatio;
  final Brightness statusBrightness;
  final Brightness navBrightness;
}

/// Every job in [manifest], composed and captured.
///
/// Answers `{'written': [paths], 'failures': {path: why}}` — the two halves a
/// host needs, and a job that is not in the first is in the second. Both name a
/// job by its `out`, because a slug does not: a set may hold one screen twice,
/// as `02-menu` and `05-menu`. Visible so a test can put a job in front of it
/// directly: the alternative is reaching the harness through a spawned
/// `flutter_tester` and a service extension, which tests the transport rather
/// than the rule.
///
/// What that does not cover is an asset. `flutter test` answers asset reads
/// from Dart, inside the test's own zone, where this program's guest asks the
/// engine, whose answer arrives on the real event loop. A frame that composes
/// under the first can wait for its logo forever in the second, so a frame
/// that draws assets is tested through the guest.
///
/// [imageWait] is how long one job waits for what its frame draws.
@visibleForTesting
Future<Map<String, Object?>> composeStoreFrames(
  StoreFrame Function(StoreShot shot) build, {
  required String manifest,
  Duration imageWait = storeFrameImageWait,
}) async {
  var jobs = [
    for (var entry in (jsonDecode(
      File(manifest).readAsStringSync(),
    ) as List).cast<Map<String, Object?>>())
      _Job(entry),
  ];

  var written = <String>[];
  var failures = <String, String>{};

  // The first error each job met, by its `out`. The test binding keeps one
  // error and folds a second into "Multiple exceptions (2) were detected",
  // which says nothing about either, and a frame whose headline and caption
  // both fail is an ordinary way to have two. The first is the cause; what
  // follows it is often only the error screen not fitting.
  var firstErrors = <String, String>{};

  // Declared and run the way the previews harness runs its audit: a `tester` is
  // the only thing that can pump and capture, and a `Declarer` of our own is
  // how a program with no test runner gets one.
  var declarer = Declarer();
  declarer.declare(() {
    for (var job in jobs) {
      testWidgets(job.slug, (tester) async {
        // What the job before this one left: `rootBundle` hands out the
        // futures of earlier reads, and one that belongs to a finished test
        // never completes again.
        rootBundle.clear();
        // An image that job never finished would be waited for by every job
        // after it. Only then, because a decode that did finish is shared: a
        // panorama paints the same neighbours in job after job.
        if (PaintingBinding.instance.imageCache.pendingImageCount > 0 ||
            RealWork.pending > 0) {
          resetAnnouncedWork();
        }
        var device = deviceById(job.device);
        if (device == null) {
          throw StateError(
            'no device "${job.device}" — the host resolved it, so this is a '
            'version disagreement between the harness and the tool.',
          );
        }
        var canvas = StoreCanvas(
          width: job.canvasWidth,
          height: job.canvasHeight,
          pixelRatio: job.canvasRatio,
        );
        // The canvas is the whole viewport, at its own ratio, so what
        // `toImage` produces below is already the store's exact pixel size
        // and nothing is resampled afterwards.
        var reset = applyScenarioRunArgs(
          tester,
          ScenarioRunArgs(
            size: Size(canvas.logicalWidth, canvas.logicalHeight),
            pixelRatio: canvas.pixelRatio,
          ),
        );
        var reportError = FlutterError.onError;
        FlutterError.onError = (details) {
          firstErrors[job.out] ??= details.exceptionAsString();
          reportError?.call(details);
        };
        try {
          var shot = StoreShot(
            image: switch (job.image) {
              var path? => _ShotImage(path),
              null => null,
            },
            set: [
              for (var path in job.set) path == null ? null : _ShotImage(path),
            ],
            imageSize: Size(device.width, device.height),
            slug: job.slug,
            index: job.index,
            total: job.total,
            locale: _localeOf(job.locale),
            device: device,
            canvas: canvas,
            statusBrightness: job.statusBrightness,
            navBrightness: job.navBrightness,
          );
          // Caches what a read returned, where `rootBundle` caches the read
          // itself, and counts the reads in flight for the landing below.
          var assets = ScenarioAssetBundle();
          await tester.pumpWidget(
            DefaultAssetBundle(
              bundle: assets,
              child: StoreFrameStage(shot: shot, child: build(shot)),
            ),
          );
          // A read and a decode happen on the real event loop, which fake time
          // never runs — so without this wait the frame is captured with the
          // app's own pixels still missing from it, and the picture is a
          // composition around a hole.
          //
          // **Every `Image` the frame placed**, not just the shot's own. It
          // was `precacheImage(shot.image, …find.byType(Image))` — singular,
          // and correct only while a frame could paint exactly one picture. A
          // panorama paints its neighbours, and each of those would have been
          // that hole. Asked of the tree rather than of the job, so what gets
          // decoded is what was actually placed: a frame that ignores
          // [StoreShot.set] pays nothing.
          //
          // The `onError` is what makes this a check rather than only a wait.
          // [precacheImage] completes its future either way — a decode that
          // failed is indistinguishable from one that worked, from the
          // `await` — so without a handler the job walked on and captured the
          // hole the precache exists to prevent, and the export reported it as
          // a screenshot. Handled here, the failure is also kept off
          // `FlutterError`, whose only account of two of these is "Multiple
          // exceptions (2) were detected", naming neither file.
          //
          // **Announced, and not awaited here.** The load of an asset has
          // several links, and the `Image` in the tree started it inside the
          // fake zone, where a link's continuation runs only when fake time is
          // pumped. Awaited inside `runAsync`, where nothing pumps, a precache
          // that joins that load waits forever. The landing takes turns of
          // both clocks until everything announced has arrived, which also
          // covers the pictures that are not an `Image` at all: a
          // `DecorationImage`, or a vector drawing read through the bundle.
          var unreadable = <String, Object>{};
          for (var element in find.byType(Image).evaluate()) {
            var provider = (element.widget as Image).image;
            var kind = provider is _ShotImage ? 'capture' : 'image';
            unawaited(
              RealWork.track(
                precacheImage(
                  provider,
                  element,
                  onError: (error, _) {
                    unreadable['unreadable $kind $provider'] ??= error;
                    // The cache goes on counting a failed decode as pending,
                    // and the landing would wait out its whole allowance on
                    // a picture whose answer is already in.
                    unawaited(
                      provider.evict(
                        configuration: createLocalImageConfiguration(element),
                      ),
                    );
                  },
                ),
                label: '$provider',
              ),
            );
          }
          var (:landed, settled: _, guessed: _) = await landRealWork(
            tester,
            Settle.none,
            settled: !tester.binding.hasScheduledFrame,
            budget: RealWorkBudget(trackedWait: imageWait, wait: imageWait),
            assets: assets,
          );
          if (unreadable.isNotEmpty) {
            // Reported and **not written**: a store screenshot with a hole in
            // it is worse than a set that is visibly one short, because only
            // one of the two is noticed before upload.
            failures[job.out] = [
              for (var MapEntry(key: what, value: error) in unreadable.entries)
                '$what: $error',
            ].join('\n');
            return;
          }
          if (!landed) {
            // What the frame threw first, when it did: a background that
            // fails to decode throws, and stays pending as well.
            failures[job.out] = switch (tester.takeException()) {
              null => _stillLoading(pendingRealWork(assets), imageWait),
              var thrown => firstErrors[job.out] ?? '$thrown',
            };
            return;
          }
          await tester.pump();
          // A frame that threw while it built or laid out is on screen as
          // Flutter's error widget, and the exception is only reported once
          // the job ends. Captured, that error screen was written and counted
          // as a screenshot. Taken here, it is reported and not written,
          // which is also how a frame refuses a shot it cannot draw.
          if (tester.takeException() case var thrown?) {
            failures[job.out] = firstErrors[job.out] ?? '$thrown';
            return;
          }
          await _capture(tester, job.out);
          written.add(job.out);
        } finally {
          FlutterError.onError = reportError;
          reset();
        }
      });
    }
  });

  var suite = Suite(declarer.build(), SuitePlatform(Runtime.vm));
  for (var (index, test) in suite.group.entries.cast<backend.Test>().indexed) {
    var live = test.load(suite);
    var priorReporter = reportTestException;
    reportTestException = (details, _) {
      var out = jobs[index].out;
      failures[out] ??= firstErrors[out] ?? details.exceptionAsString();
    };
    try {
      await live.run();
    } finally {
      reportTestException = priorReporter;
    }
  }

  return {'written': written, if (failures.isNotEmpty) 'failures': failures};
}

/// How long one image of the set waits for what its frame draws.
///
/// Reached only by a load that never completes, so it is far above what a
/// slow machine needs to decode a whole set's captures into one panorama.
/// Without it, one such load held the export forever.
const storeFrameImageWait = Duration(seconds: 10);

/// Why a frame whose pictures did not all arrive was not captured, naming
/// what can be named: an `Image` has a provider, where a background or a
/// vector drawing is only counted.
String _stillLoading(Map<String, Object?> pending, Duration waited) {
  var named = (pending['tracked'] as List?)?.cast<String>() ?? const [];
  var what = named.isNotEmpty
      ? named.toSet().join(', ')
      : 'a picture the frame draws outside an Image widget';
  return 'still loading after ${waited.inSeconds} seconds: $what';
}

/// A capture on disk, read when something resolves it and not before.
///
/// The laziness is the point: [StoreShot.set] is the whole set, so an eager
/// provider makes every job read every file — 225 reads for a fifteen-shot set,
/// nearly all of them for pictures no frame paints.
///
/// **Why this is not a `FileImage`.** `FileImage` is lazy already and slow to
/// land here, for a reason that is about the test binding rather than about
/// files. An `Image` in the pumped tree resolves its own provider during
/// `pumpWidget`, so the load starts inside `FakeAsync`'s zone — where
/// `scheduleMicrotask` is overridden to a queue that only `flushMicrotasks`
/// drains, and only `pump` calls that. `FileImage`'s load awaits
/// `File.length()`, whose completion arrives on the real event loop but whose
/// continuation is scheduled as one of those queued microtasks. `runAsync`
/// runs the real loop and drains that queue only as it closes, so the load
/// advances one step per turn of the landing: measured, five turns to finish
/// one PNG. A precache awaited inside a single `runAsync` — which finds the
/// very same parked completer in the image cache — waits on it forever.
///
/// Reading with `readAsBytesSync` removes every `dart:io` await, leaving only
/// the engine's own decode — which completes through a synchronous completer,
/// resuming in place rather than through the queue. That is the shape
/// `MemoryImage` has, and the reason it worked.
///
/// Keyed by path **and by what was at it**, so two jobs painting the same
/// neighbour share one decode through the image cache — where the eager
/// `MemoryImage`s, compared by byte identity, could only ever share within a
/// job — and a rerun over a rewritten capture does not.
///
/// The second half of that key is not optional, and the reason is the guest.
/// `StoreFrameRunner` keeps it warm on purpose, `flutter_test` never clears
/// `PaintingBinding.imageCache`, and the capture path an export composes from
/// is fully deterministic — same output, same store, same class, same locale,
/// same numbered name, run after run. A key of path alone therefore *hits* on
/// the previous export's decode: the app changes, the capture on disk changes,
/// and the composition ships the pixels from last time. Measured before this
/// stamp existed, driving two composes over one path whose bytes were replaced
/// in between: byte-identical output. The same key also cached the *failure* of
/// an unreadable capture, so fixing one and exporting again kept reporting it
/// broken until the studio was restarted.
///
/// A stat rather than a hash of the bytes, because the bytes are what this
/// exists not to read. Resolution is the filesystem's — measured here at
/// microseconds, and an export is tens of seconds of running an app, so two
/// captures at one path never share a stamp. A missing file stats to
/// `notFound`, size -1 and epoch, which is a stable key that fails at read time
/// like any other unreadable capture rather than throwing here.
///
/// Two tests hold this in place: `test/store/shot_image_test.dart` for the
/// load's shape, and `test/store/compose_freshness_test.dart` for the stamp —
/// which composes twice over one path and fails if the second one is the
/// first one again.
class _ShotImage extends ImageProvider<_ShotImage> {
  _ShotImage(this.path) : _stamp = _stampOf(path);

  final String path;

  /// What was at [path] when the job was built — mtime and length.
  final String _stamp;

  static String _stampOf(String path) {
    var stat = File(path).statSync();
    return '${stat.modified.microsecondsSinceEpoch}:${stat.size}';
  }

  @override
  Future<_ShotImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_ShotImage>(this);

  @override
  ImageStreamCompleter loadImage(_ShotImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
        codec: _load(decode),
        scale: 1,
        debugLabel: path,
        informationCollector: () => [ErrorDescription('Path: $path')],
      );

  Future<ui.Codec> _load(ImageDecoderCallback decode) async => decode(
    await ui.ImmutableBuffer.fromUint8List(File(path).readAsBytesSync()),
  );

  @override
  bool operator ==(Object other) =>
      other is _ShotImage && other.path == path && other._stamp == _stamp;

  @override
  int get hashCode => Object.hash(path, _stamp);

  @override
  String toString() => 'StoreShotImage("$path")';
}

/// `fr-CA` into a `Locale`, because that is the spelling a declaration uses and
/// `Locale` wants the halves apart.
Locale _localeOf(String tag) {
  var parts = tag.split(RegExp('[-_]'));
  return parts.length > 1 ? Locale(parts.first, parts[1]) : Locale(parts.first);
}

/// The composed frame, as a PNG at the canvas's exact pixel size.
Future<void> _capture(WidgetTester tester, String out) async {
  // A real-async turn, like every other capture in this codebase: `toImage`
  // completes on the real event loop, which fake time never runs.
  await tester.runAsync(() async {
    var view = tester.binding.renderViews.single;
    var layer = view.debugLayer! as OffsetLayer;
    var dpr = view.flutterView.devicePixelRatio;
    await gpuSubmissionsDone();
    var image = await layer.toImage(Offset.zero & (view.size * dpr));
    var data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    image.dispose();
    File(out).parent.createSync(recursive: true);
    File(out).writeAsBytesSync(data.buffer.asUint8List());
  });
}
