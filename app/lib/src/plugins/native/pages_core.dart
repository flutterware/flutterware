import 'dart:async';
import 'dart:io';

import 'package:flutterware/plugins.dart';
import 'package:path/path.dart' as p;

import '../../comparison/pages_half.dart';
import '../../pages/page_browser.dart';
import '../../pages/pages_index.dart';
import '../../pages/pages_server.dart';
import '../../session/job.dart';
import '../plugin_core.dart';
import '../plugin_host.dart';

const _pluginDescription =
    'HTML pages and emails a server renders, photographed in a pinned '
    'headless Chrome. `fw compare` shows what a branch changed in them.';

PluginCore pagesCoreFactory(PluginHost host) => PagesCore(host);

class PagesCore extends PluginCore {
  PagesCore(super.host);

  /// The declared packages that exist in this worktree, as declared.
  List<String> get packages => [
    for (var path in host.packagePaths)
      if (host.workspace.exists(path)) path,
  ];

  /// What [package] declares. [checkoutPath] is the package's path relative
  /// to a checkout root, when that is not the path it was declared under.
  PagesPackageSpec? specFor(String package, {String? checkoutPath}) {
    for (var config in host.packageConfigs) {
      if (config['path'] != package) continue;
      return PagesPackageSpec.fromConfig(
        config,
        packagePath: checkoutPath ?? package,
      );
    }
    return null;
  }

  @override
  PluginReport get report => PluginReport(
    id: host.id,
    label: host.label,
    description: _pluginDescription,
    children: [
      for (var package in packages)
        PluginChild(
          id: package,
          label: package == '.' ? 'root' : package,
          status: Status.info(described(specFor(package)?.serve)),
        ),
    ],
    actions: [
      PluginAction(
        'screenshot',
        'Screenshot',
        returns: Artifact,
        description:
            'Photograph one sample at one viewport, the way `fw compare` '
            "does: starts the package's pages command, loads the sample in "
            'the pinned headless Chrome (downloaded the first time), waits for its '
            'fonts and writes the whole page as a PNG. An unknown sample is '
            'refused with the list of samples the command serves.',
        parameters: [
          const ActionParameter(
            'sample',
            'Sample',
            description:
                'The sample id, as `/index.json` lists it: `site/home`.',
          ),
          const ActionParameter(
            'viewport',
            'Viewport',
            required: false,
            description:
                'A viewport name the sample or package declares, or '
                '<width>x<height>. The first declared one when omitted.',
          ),
          if (packages.length > 1)
            ActionParameter(
              'package',
              'Package',
              kind: ActionParameterKind.choice,
              required: false,
              description: 'Which declared package; the first when omitted',
              options: [for (var path in packages) ActionOption(path)],
            ),
          const ActionParameter(
            'output',
            'Output',
            required: false,
            description:
                'Where to write, relative to the worktree; defaults under '
                "the package's build/flutterware/pages/",
          ),
        ],
      ),
    ],
    view: PluginView([
      if (packages.isEmpty)
        const ViewText(
          'This plugin has no packages. Add them in tool/flutterware.dart.',
          tone: Tone.warn,
        )
      else
        for (var package in packages)
          ViewSection(package, [
            ViewField('Serves with', described(specFor(package)?.serve)),
            if (specFor(package)?.inputs case var inputs?
                when inputs.isNotEmpty)
              ViewField('Also reads', inputs.join(', ')),
            ViewField(
              'Viewports',
              [
                for (var viewport
                    in specFor(package)?.viewports ?? PageViewport.defaults)
                  '${viewport.name} ${viewport.width}×${viewport.height}',
              ].join(', '),
            ),
          ]),
      const ViewText(
        '`fw compare` photographs every sample on both sides and lists what '
        'changed on the Changes screen.',
      ),
    ]),
  );

  static String described(StackRun? run) => switch (run) {
    ScriptRun(:var path, :var args) => ['dart run', path, ...args].join(' '),
    CommandRun(:var command) => command.join(' '),
    ToolRun(:var name, :var args) => [name, ...args].join(' '),
    null => 'nothing declared',
  };

  @override
  Future<Object?> invoke(
    String actionId, {
    Map<String, Object?> arguments = const {},
  }) async {
    if (actionId != 'screenshot') {
      return super.invoke(actionId, arguments: arguments);
    }
    return _screenshot(arguments);
  }

  Future<Artifact> _screenshot(Map<String, Object?> arguments) async {
    if (packages.isEmpty) {
      throw ActionRefusal(
        'this plugin has no packages; add them in tool/flutterware.dart',
      );
    }
    var package = arguments['package'] as String? ?? packages.first;
    var spec = packages.contains(package) ? specFor(package) : null;
    if (spec == null) {
      throw ActionRefusal(
        '"$package" declares no pages. Declared: ${packages.join(', ')}',
      );
    }
    var sampleId = arguments['sample'];
    if (sampleId is! String || sampleId.isEmpty) {
      throw ActionRefusal('screenshot needs a sample id, such as `site/home`');
    }

    var directory = p.join(host.worktree.path, package);
    PagesServer server;
    try {
      server = await PagesServer.start(
        argv: await pagesArgv(spec.serve, dart: host.workspace.flutterSdk.dart),
        workingDirectory: directory,
      );
    } on PagesServerFailed catch (e) {
      throw ActionRefusal("$package's pages command: $e");
    }
    PageBrowser? browser;
    try {
      PagesIndex index;
      try {
        index = await server.index();
      } on PagesServerFailed catch (e) {
        throw ActionRefusal("$package's pages server: $e");
      }
      var sample = index.samples.where((s) => s.id == sampleId).firstOrNull;
      if (sample == null) {
        throw ActionRefusal(
          'no sample "$sampleId" in $package. It serves: '
          '${index.samples.map((s) => s.id).join(', ')}',
        );
      }
      var viewport = _viewport(
        arguments['viewport'] as String?,
        sample.viewports ?? spec.viewports,
      );
      browser = await PageBrowser.launch();
      var shot = await browser.capture(
        server.origin.resolve(sample.path),
        viewport,
      );
      var png = shot.png;
      if (png == null) {
        throw ActionRefusal('"$sampleId" ${shot.failure ?? 'drew nothing'}');
      }
      var relative =
          arguments['output'] as String? ??
          p.join(
            package == '.' ? '' : package,
            'build',
            'flutterware',
            'pages',
            '${pageRowId(sample.id, viewport.name).replaceAll('/', '_')}.png',
          );
      var file = File(p.join(host.worktree.path, relative));
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(png);
      return Artifact(
        kind: Artifact.png,
        address: Address(
          worktree: host.worktree.name,
          plugin: host.id,
          segments: [package, ...sample.id.split('/'), viewport.name],
        ),
        path: relative,
        meta: {
          'viewport': viewport.toJson(),
          'status': shot.status,
          if (shot.problems.isNotEmpty) 'problems': shot.problems,
        },
      );
    } finally {
      await browser?.close();
      await server.stop();
    }
  }

  static PageViewport _viewport(String? asked, List<PageViewport> declared) {
    if (asked == null) return declared.first;
    for (var viewport in declared) {
      if (viewport.name == asked) return viewport;
    }
    var size = RegExp(r'^(\d+)x(\d+)$').firstMatch(asked);
    if (size != null) {
      return PageViewport(
        asked,
        width: int.parse(size[1]!),
        height: int.parse(size[2]!),
      );
    }
    throw ActionRefusal(
      'no viewport "$asked". Declared: '
      '${declared.map((v) => v.name).join(', ')}, or give <width>x<height>.',
    );
  }
}
