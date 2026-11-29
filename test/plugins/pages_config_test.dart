import 'package:flutterware/plugins.dart';
import 'package:test/test.dart';

void main() {
  const server = Pkg('server');

  test('a package rides the manifest with its command and viewports', () {
    var config = Pages(
      packages: [
        .new(
          server,
          serve: StackRun.script('tool/pages_server.dart'),
          inputs: ['web/'],
        ),
      ],
    ).config;
    expect(config, {
      'packages': [
        {
          'path': 'server',
          'serve': {'script': 'tool/pages_server.dart'},
          'inputs': ['web/'],
          'viewports': [
            {'name': 'phone', 'width': 390, 'height': 844},
            {'name': 'computer', 'width': 1280, 'height': 800},
          ],
        },
      ],
    });
  });

  test('a command in any language and its own viewports', () {
    var config = Pages(
      packages: [
        .new(
          server,
          serve: StackRun.command(['node', 'pages.js']),
          viewports: [PageViewport('email', width: 600, height: 800, scale: 2)],
        ),
      ],
    ).config;
    var package = (config['packages']! as List).single as Map;
    expect(package['serve'], {
      'command': ['node', 'pages.js'],
    });
    expect(package['viewports'], [
      {'name': 'email', 'width': 600, 'height': 800, 'scale': 2.0},
    ]);
    expect(
      PageViewport.fromJson((package['viewports'] as List).single),
      PageViewport('email', width: 600, height: 800, scale: 2),
    );
  });

  test('two viewports of one name are refused', () {
    expect(
      () => Pages(
        packages: [
          .new(
            server,
            serve: StackRun.script('tool/pages_server.dart'),
            viewports: [
              PageViewport('phone', width: 390, height: 844),
              PageViewport('phone', width: 360, height: 800),
            ],
          ),
        ],
      ).config,
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'Package "server": two viewports are named "phone".',
        ),
      ),
    );
  });

  test('a viewport name goes into row ids, so it is a plain word', () {
    expect(
      PageViewport('wide screen', width: 1, height: 1).problem,
      contains('letters, digits'),
    );
    expect(
      PageViewport.fromJson({'name': 'x', 'width': 0, 'height': 9}),
      isNull,
    );
  });
}
