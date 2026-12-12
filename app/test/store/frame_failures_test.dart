import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutterware/plugins.dart';
// ignore: implementation_imports
import 'package:flutterware/src/log_client.dart';
import 'package:flutterware/store_report.dart';
import 'package:flutterware_app/src/context.dart';
import 'package:flutterware_app/src/plugins/native/store_core.dart';
import 'package:flutterware_app/src/plugins/native/store_plugin.dart'
    show storeFrameFailuresOf, storeOutcomeOf;
import 'package:flutterware_app/src/plugins/native/store_results.dart';
import 'package:flutterware_app/src/plugins/plugin_host.dart';
import 'package:flutterware_app/src/scenarios/axes.dart';
import 'package:flutterware_app/src/scenarios/runner.dart';
import 'package:flutterware_app/src/shell/workspace.dart';
import 'package:flutterware_app/src/shell/worktree.dart';
import 'package:flutterware_app/src/store/frame_runner.dart';
import 'package:flutterware_app/src/utils/flutter_sdk.dart';
import 'package:path/path.dart' as p;

/// An image whose frame failed says why, everywhere an export is read: the
/// action's result, the manifest, and the panel's words.
///
/// The export is the real one over two fakes: a run that captures *Welcome*
/// and *Menu*, and a composer that fails the images it is told to.
void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('store-failures');
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: shop\n');
  });

  tearDown(() => root.deleteSync(recursive: true));

  StoreCore coreFor(Map<String, String> failing) {
    var worktree = Worktree(path: root.path);
    return StoreCore(
      PluginHost(
        id: storePluginId,
        label: 'Store',
        worktree: worktree,
        workspace: Workspace(
          root: worktree.path,
          declared: [const Pkg('.')],
          discovered: const ['.'],
          appContext: AppContext(logger: LogClient.print()),
          flutterSdk: FlutterSdkPath('/tmp/flutter'),
        ),
        config: {
          'apps': [
            const StoreShotsApp(
              Pkg('.'),
              frame: 'lib/store_frame.dart',
              listings: [
                Listing.appStore(
                  classes: [AppStoreClass.iphone69],
                  locales: {'en': 'en-US'},
                ),
              ],
            ).toJson(),
          ],
        },
      ),
      runner: (app) => _FakeRunner(),
      composer: (app) => _FakeComposer(failing),
    );
  }

  Future<StoreExportResult> export(
    StoreCore core, [
    Map<String, Object?> arguments = const {},
  ]) async =>
      (await core.invoke('export', arguments: arguments))! as StoreExportResult;

  const menu = 'iphone-6-9-02-menu.png';
  const welcome = 'iphone-6-9-01-welcome.png';

  test('the result names the image and its reason', () async {
    var result = await export(coreFor({menu: 'Bad state: no headline'}));

    expect(result.apps.single.error, isNull);
    expect(result.count, 1);
    var set = result.apps.single.sets.single;
    expect(set.images, [welcome]);
    expect(set.framesFailed, 1);
    expect(set.frameFailures, {menu: 'Bad state: no headline'});
    // What `fw run` prints and an MCP client is sent.
    expect(
      jsonEncode(result.toJson()),
      contains('"frameFailures":{"$menu":"Bad state: no headline"}'),
    );
  });

  test('the manifest keeps it', () async {
    var core = coreFor({menu: 'Bad state: no headline'});
    await export(core);

    var set = core.manifestOf(core.apps.single).sets.single;
    expect(set.images, [welcome]);
    expect(set.framesFailed, 1);
    expect(set.frameFailures, {menu: 'Bad state: no headline'});
  });

  test('an export with no failures has none to name', () async {
    var core = coreFor(const {});
    var set = (await export(core)).apps.single.sets.single;

    expect(set.images, [welcome, menu]);
    expect(set.framesFailed, 0);
    expect(set.frameFailures, isEmpty);
    expect(
      core.manifestOf(core.apps.single).sets.single.frameFailures,
      isEmpty,
    );
  });

  // Nothing was written, which is also what a misspelled `--shot` leaves, and
  // the export used to say that one for both.
  test('a narrowed shot whose frame fails is not a shot not found', () async {
    var core = coreFor({menu: 'Bad state: no headline'});

    var failed = await export(core, {'shot': 'menu'});
    expect(failed.apps.single.error, isNull);
    expect(failed.apps.single.sets.single.frameFailures, {
      menu: 'Bad state: no headline',
    });

    var misspelled = await export(core, {'shot': 'menuu'});
    expect(misspelled.apps.single.error, contains('matched nothing'));
  });

  group("the panel's line once an export ends", () {
    StoreExportResult result({
      List<String> images = const [],
      Map<String, String> failures = const {},
      String? error,
      int apps = 1,
    }) => StoreExportResult(
      count: images.length * apps,
      apps: [
        for (var index = 0; index < apps; index++)
          StoreExportApp(
            app: 'shop$index',
            output: '/out/shop$index',
            error: error,
            sets: [
              StoreExportSet(
                store: 'app-store',
                deviceClass: 'iphone-6-9',
                locale: 'fr-FR',
                directory: 'ios/fr-FR',
                width: 1320,
                height: 2868,
                images: images,
                framesFailed: failures.length,
                frameFailures: failures,
              ),
            ],
          ),
      ],
    );

    test('counts the images when they were all written', () {
      expect(storeOutcomeOf(result(images: ['a.png'])), '1 image written');
      expect(
        storeOutcomeOf(result(images: ['a.png', 'b.png'])),
        '2 images written',
      );
    });

    test('names the image that was not, and why', () {
      expect(
        storeOutcomeOf(
          result(images: ['a.png'], failures: {'b.png': 'no headline for fr'}),
        ),
        '1 image written, 1 not written. '
        'ios/fr-FR/b.png: no headline for fr',
      );
    });

    test('gives the first of several, on one line', () {
      expect(
        storeOutcomeOf(
          result(
            failures: {
              'a.png': 'A RenderFlex overflowed.\nThe relevant widget was: Row',
              'b.png': 'something else',
            },
          ),
        ),
        '0 images written, 2 not written. '
        'First: ios/fr-FR/a.png: A RenderFlex overflowed.',
      );
    });

    test('says which app, when several were exported', () {
      expect(
        storeOutcomeOf(result(failures: {'a.png': 'no headline'}, apps: 2)),
        '0 images written, 2 not written. '
        'First: shop0/ios/fr-FR/a.png: no headline',
      );
    });

    test('an app that could not be run at all comes first', () {
      expect(
        storeOutcomeOf(
          result(failures: {'a.png': 'no headline'}, error: 'it broke'),
        ),
        'it broke',
      );
    });
  });

  group("the set's card", () {
    StoreShotsSet set(int failed, [Map<String, String> failures = const {}]) =>
        StoreShotsSet(
          app: 'shop',
          store: 'play',
          deviceClass: 'phone',
          appLocale: 'en',
          storeLocale: 'en-US',
          output: '/out',
          directory: 'play/phone',
          images: const [],
          framesFailed: failed,
          frameFailures: failures,
          exportedAt: DateTime(2026, 12, 11),
        );

    test('names each image with its reason', () {
      expect(
        storeFrameFailuresOf(set(1, {'a.png': 'no headline'})),
        '1 image was not written, because its frame failed:\n'
        'a.png: no headline',
      );
      expect(
        storeFrameFailuresOf(set(2, {'a.png': 'one\nmore', 'b.png': 'two'})),
        '2 images were not written, because their frames failed:\n'
        'a.png: one\n'
        'b.png: two',
      );
    });

    test('stops at three', () {
      expect(
        storeFrameFailuresOf(
          set(5, {for (var name in 'abcde'.split('')) '$name.png': 'no'}),
        ),
        endsWith('a.png: no\nb.png: no\nc.png: no\nand 2 more'),
      );
    });

    test('has the count alone, from a manifest with no reasons', () {
      expect(
        storeFrameFailuresOf(set(2)),
        '2 images were not written. Export again to see why.',
      );
    });
  });
}

/// One scenario that names two screens.
class _FakeRunner extends ScenarioRunner {
  _FakeRunner()
    : super(packageRoot: '/none', directory: 'none', flutterSdkRoot: '/none');

  @override
  Future<Map<String, Object?>> run({
    required String outDir,
    String? file,
    String? scenario,
    String? tag,
    ScenarioAxes axes = const ScenarioAxes(),
    String? unspecifiedDevice,
    int? jobs,
    double? captureScale,
    bool captureRaw = false,
    ScenarioPixels pixels = ScenarioPixels.all,
    int? expandTranslations,
    bool narrowestDevice = false,
    bool captureNative = false,
    FilmSettings? film,
    bool filmReel = false,
    Duration? recordInterval,
    double? recordScale,
    int recordMaxFrames = 90,
    DateTime? clock,
    ScenarioNetwork? network,
    ScenarioNetwork? projectNetwork,
    String? networkStore,
  }) async => {
    'ms': 5,
    'scenarios': [
      {
        'file': 'test/listing_test.dart',
        'name': 'Listing',
        'ok': true,
        'ms': 3,
        'steps': [
          for (var (index, name) in ['Welcome', 'Menu'].indexed)
            {
              'index': index + 1,
              'name': name,
              'auto': false,
              'image': _write(p.join(outDir, '$index.png')),
              'format': 'png',
              'width': 440,
              'height': 956,
            },
        ],
      },
    ],
  };

  @override
  Future<void> dispose() async {}
}

/// Writes every job but the ones in [failing], which it answers the reason of,
/// the way the harness answers.
class _FakeComposer extends StoreFrameRunner {
  _FakeComposer(this.failing)
    : super(packageRoot: '/none', flutterSdkRoot: '/none', frameFile: 'none');

  /// Image file name to why it fails.
  final Map<String, String> failing;

  @override
  Future<Map<String, Object?>> compose(
    List<Map<String, Object?>> jobs, {
    required String manifestPath,
  }) async {
    var outs = [for (var job in jobs) job['out']! as String];
    return {
      'written': [
        for (var out in outs)
          if (!failing.containsKey(p.basename(out))) _write(out),
      ],
      'failures': {for (var out in outs) out: ?failing[p.basename(out)]},
    };
  }

  @override
  Future<void> dispose() async {}
}

String _write(String path) {
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(const [1, 2, 3]);
  return path;
}
