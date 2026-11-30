import 'first_party.dart' show StackRun, ScriptRun;
import 'package.dart';
import 'plugin.dart';

/// The line a pages command prints once it serves, followed by the origin it
/// serves at: `fw-pages-origin http://[::1]:51234`.
const pagesOriginLine = 'fw-pages-origin';

/// The short form of [pagesOriginLine], followed by a port alone:
/// `fw-pages-port 51234`, read as `http://localhost:51234`.
const pagesPortLine = 'fw-pages-port';

/// Where a pages command lists its samples.
const pagesIndexPath = '/index.json';

/// Pages: the HTML a server renders, such as a site's pages or the emails an
/// app sends, so `fw compare` can show what a branch changed in them.
///
/// ```dart
/// fw.use(
///   Pages(
///     packages: [
///       .new(server, serve: StackRun.script('tool/pages_server.dart')),
///     ],
///   ),
/// );
/// ```
///
/// [PagesPackage.serve] starts a server that lists its samples at
/// [pagesIndexPath] and answers each one's HTML. flutterware runs it in both
/// checkouts of a comparison and photographs every sample in a browser.
class Pages extends Plugin {
  Pages({this.packages = const [], String? label})
    : super(pagesPluginId, label: label ?? 'Pages');

  final List<PagesPackage> packages;

  @override
  Map<String, Object?> get config {
    for (var package in packages) {
      if (package.problem case var problem?) {
        throw StateError('Package "${package.path}": $problem');
      }
    }
    return {
      'packages': [for (var package in packages) package.toJson()],
    };
  }
}

const pagesPluginId = 'flutterware.pages';

class PagesPackage extends PluginPackage {
  const PagesPackage(
    super.pkg, {
    required this.serve,
    this.inputs = const [],
    this.viewports = PageViewport.defaults,
  });

  /// The command that serves this package's samples, run in the package's
  /// directory: `StackRun.script('tool/pages_server.dart')`, or
  /// `StackRun.command([...])` for a server in any language.
  ///
  /// It starts an HTTP server on a free port of a loopback address and prints
  /// that address on a line of its own: `fw-pages-origin http://[::1]:51234`
  /// ([pagesOriginLine]). Bind an address, such as
  /// `InternetAddress.loopbackIPv6`, rather than `localhost`: `localhost` is
  /// both `127.0.0.1` and `::1`, and another process may hold the same port on
  /// the other one and answer in the server's place. `fw-pages-port <port>`
  /// ([pagesPortLine]) is read as `http://localhost:<port>`. It serves until
  /// its standard input closes, then exits.
  ///
  /// `GET /index.json` lists the samples:
  ///
  /// ```json
  /// {"samples": [
  ///   {"id": "site/home", "name": "Home", "group": "Site", "path": "/site/home"},
  ///   {"id": "email/welcome", "name": "Welcome", "group": "Emails",
  ///    "path": "/email/welcome", "subject": "Welcome", "text": "Hello…",
  ///    "viewports": [{"name": "email", "width": 600, "height": 800}]}
  /// ]}
  /// ```
  ///
  /// Each `path` answers the sample's HTML, and the server also answers every
  /// stylesheet, font and image its pages load, at the paths they load them
  /// from. `name`, `group`, `subject`, `text` and `viewports` are optional.
  final StackRun serve;

  /// Files and folders the pages read besides the Dart code [serve] imports,
  /// relative to the package: `['web/', 'templates/']`.
  ///
  /// When [serve] is a [StackRun.script], a comparison skips this package
  /// when nothing the script imports and nothing listed here changed. List
  /// every stylesheet, font, image or template the server reads from disk, or
  /// a change to one is reported as no change. A [StackRun.command] is always
  /// run.
  final List<String> inputs;

  /// The window sizes every sample is photographed at, unless a sample names
  /// its own. A phone and a computer by default.
  final List<PageViewport> viewports;

  String? get problem {
    if (serve case ScriptRun(:var path) when path.trim().isEmpty) {
      return 'serve names no script.';
    }
    if (viewports.isEmpty) return 'viewports is empty.';
    var names = <String>{};
    for (var viewport in viewports) {
      if (viewport.problem case var problem?) return problem;
      if (!names.add(viewport.name)) {
        return 'two viewports are named "${viewport.name}".';
      }
    }
    return null;
  }

  @override
  Map<String, Object?> toJson() => {
    ...super.toJson(),
    'serve': serve.toJson(),
    if (inputs.isNotEmpty) 'inputs': inputs,
    'viewports': [for (var viewport in viewports) viewport.toJson()],
  };
}

/// A browser window size a page is photographed at.
class PageViewport {
  const PageViewport(
    this.name, {
    required this.width,
    required this.height,
    this.scale = 1,
  });

  static const phone = PageViewport('phone', width: 390, height: 844);
  static const computer = PageViewport('computer', width: 1280, height: 800);
  static const defaults = [phone, computer];

  /// Part of every row's id, `site/home@phone`, so keep it short.
  final String name;

  final int width;

  /// The window's height. The picture is the whole page, however tall.
  final int height;

  /// Device pixels per CSS pixel.
  final double scale;

  String? get problem {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(name)) {
      return 'the viewport "$name" needs a name of letters, digits, "-" or '
          '"_".';
    }
    if (width < 1 || height < 1) {
      return 'the viewport "$name" is $width × $height.';
    }
    if (scale <= 0) return 'the viewport "$name" has a scale of $scale.';
    return null;
  }

  Map<String, Object?> toJson() => {
    'name': name,
    'width': width,
    'height': height,
    if (scale != 1) 'scale': scale,
  };

  /// Null for a shape this build cannot read.
  static PageViewport? fromJson(Object? json) {
    if (json is! Map) return null;
    var name = json['name'];
    var width = json['width'];
    var height = json['height'];
    if (name is! String || width is! num || height is! num) return null;
    var viewport = PageViewport(
      name,
      width: width.round(),
      height: height.round(),
      scale: (json['scale'] as num?)?.toDouble() ?? 1,
    );
    return viewport.problem == null ? viewport : null;
  }

  @override
  bool operator ==(Object other) =>
      other is PageViewport &&
      other.name == name &&
      other.width == width &&
      other.height == height &&
      other.scale == scale;

  @override
  int get hashCode => Object.hash(name, width, height, scale);
}
