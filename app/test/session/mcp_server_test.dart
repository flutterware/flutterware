import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutterware/plugins.dart' show Address, Artifact;
import 'package:flutterware/src/constants.dart';
import 'package:flutterware_app/src/plugins/native/dev_stack_core.dart';
import 'package:flutterware_app/src/plugins/native/dev_stack_results.dart';
import 'package:flutterware_app/src/plugins/native/run_plugin.dart';
import 'package:flutterware_app/src/plugins/plugin_core.dart';
import 'package:flutterware_app/src/session/cli.dart';
import 'package:flutterware_app/src/session/mcp_server.dart';
import 'package:flutterware_app/src/shell/repo_layout.dart';
import 'package:flutterware_app/src/utils/flutter_sdk.dart';
import 'package:flutterware_app/src/utils/run_dir.dart';
import 'package:path/path.dart' as p;
import 'package:stream_channel/stream_channel.dart';

/// What `tool/flutterware.dart` declares, in declared order.
///
/// One list, read by both tests that care: one checks the ids a client gets,
/// the other that a build with no cores still reports every one of them. Two
/// literals would mean the second silently stops covering the plugin the first
/// just gained.
const _declaredPlugins = [
  'flutterware.dependencies',
  'flutterware.assets',
  'flutterware.render',
  'flutterware.previews',
  'flutterware.scene',
  'flutterware.splash',
  'flutterware.launcher_icon',
  'flutterware.store',
  'flutterware.server',
  'flutterware.lints',
  'flutterware.dev_stack',
  'flutterware.run',
  'flutterware.worlds',
  'flutterware.scenarios',
  'flutterware.translations',
];

/// Drives the server through a real MCP client over an in-memory channel, so
/// what is asserted is what a client actually receives — tool schemas
/// included — rather than the shape of a Dart method.
void main() {
  late MCPClient client;
  late ServerConnection connection;

  late StreamController<String> toServer;
  late StreamController<String> toClient;

  setUp(() async {
    toServer = StreamController<String>();
    toClient = StreamController<String>();

    FlutterwareMcpServer(
      StreamChannel<String>(toServer.stream, toClient.sink),
      workingDirectory: Directory(findRepoRoot('..')!),
    );

    client = MCPClient(
      Implementation(name: 'flutterware test client', version: '1.0.0'),
    );
    connection = client.connectServer(
      StreamChannel<String>(toClient.stream, toServer.sink),
    );
    await connection.initialize(
      InitializeRequest(
        protocolVersion: ProtocolVersion.latestSupported,
        capabilities: client.capabilities,
        clientInfo: client.implementation,
      ),
    );
    connection.notifyInitialized();
  });

  tearDown(() async {
    await connection.shutdown();
    await toServer.close();
    await toClient.close();
  });

  test('the declared tool list is what a client receives', () async {
    // The capability document is generated from `FlutterwareMcpServer.tools`;
    // this is what stops that list describing a surface nobody serves.
    var listed = (await connection.listTools()).tools.map((t) => t.name);
    expect(listed, FlutterwareMcpServer.tools.map((t) => t.name));
  });

  test('exposes a small fixed tool set, not one tool per action', () async {
    var tools = (await connection.listTools()).tools
        .map((t) => t.name)
        .toList();
    expect(tools, [
      'flutterware_status',
      'flutterware_actions',
      'flutterware_invoke',
      'flutterware_act',
      // The one tool that reaches no plugin: notes are a feature of the shell,
      // so there is no core to hang them off and no action to invoke.
      'flutterware_review',
    ]);
  });

  test('every argument flutterware_act advertises is forwarded', () async {
    // The schema and the forwarding list are maintained by hand in the same
    // file, and only one of them is visible to a client. When they diverge the
    // dropped argument fails in the worst way: the ambiguity refusal tells the
    // agent to pass `run`, the agent passes it, and the identical refusal
    // comes back forever. (`run` was exactly that hole.)
    var act = (await connection.listTools()).tools.singleWhere(
      (t) => t.name == 'flutterware_act',
    );
    var advertised = (act.inputSchema.properties ?? {}).keys;
    expect(advertised, unorderedEquals(FlutterwareMcpServer.actArguments));
  });

  test('flutterware_act funnels into the run plugin and reports its refusal '
      'as a readable error', () async {
    // An empty run dir of its own, not the machine's: with a real app
    // running this would otherwise observe it — or flake on its presence.
    var runDir = Directory.systemTemp.createTempSync('fw-mcp-act-');
    RunCore.runDirProvider = () => runDir.path;
    addTearDown(() {
      RunCore.runDirProvider = flutterwareRunDir;
      runDir.deleteSync(recursive: true);
    });

    var result = await connection.callTool(
      CallToolRequest(name: 'flutterware_act', arguments: {'verb': 'observe'}),
    );

    expect(result.isError, isTrue);
    var text = _text(result);
    expect(text.toLowerCase(), contains('no'));
    expect(text, isNot(contains('Unhandled')));
  });

  /// The outer layer had to learn what the inner one already knew. A call
  /// that misspells the *wrapper* key — `parameters:` for `arguments:` — used
  /// to run the action with its defaults and answer as if it had been asked,
  /// which is precisely the failure `Session._undeclared` exists to prevent one
  /// level in. Nothing downstream can catch a plausible answer to a question
  /// that was never asked.
  test('a top-level key the tool does not declare is refused', () async {
    var result = await connection.callTool(
      CallToolRequest(
        name: 'flutterware_invoke',
        arguments: {
          'plugin': 'previews',
          'action': 'list',
          'parameters': {'top': '3'},
        },
      ),
    );

    expect(result.isError, isTrue);
    var text = (result.content.single as TextContent).text;
    expect(text, contains('takes no argument "parameters"'));
    expect(
      text,
      contains('It takes: plugin, action, arguments, brief, worktree.'),
      reason: 'naming what it does take is what saves the round trip',
    );
  });

  test('and a near miss is named', () async {
    var result = await connection.callTool(
      CallToolRequest(
        name: 'flutterware_actions',
        arguments: {'plugins': 'run'},
      ),
    );
    expect(
      (result.content.single as TextContent).text,
      contains('"plugins" (did you mean `plugin`?)'),
    );
  });

  test('and every key it does not declare, not only the first', () async {
    var result = await connection.callTool(
      CallToolRequest(
        name: 'flutterware_invoke',
        arguments: {
          'plugin': 'previews',
          'action': 'list',
          'parameters': {'top': '3'},
          'brif': true,
        },
      ),
    );
    expect(
      (result.content.single as TextContent).text,
      contains(
        'takes no arguments "parameters" and "brif" (did you mean `brief`?).',
      ),
    );
  });

  test(
    'every tool closes its schema, not just the ones checked above',
    () async {
      // Declared as well as enforced, for whoever is holding the schema rather
      // than calling it — a client that validates can then refuse without a
      // round trip.
      for (var tool in (await connection.listTools()).tools) {
        expect(
          tool.inputSchema.additionalProperties,
          isFalse,
          reason: '${tool.name} accepts keys it does not document',
        );

        var result = await connection.callTool(
          CallToolRequest(name: tool.name, arguments: {'notAKey': 'x'}),
        );
        expect(result.isError, isTrue, reason: '${tool.name} took a bogus key');
        expect(
          (result.content.single as TextContent).text,
          contains('${tool.name} takes no argument "notAKey"'),
        );
      }
    },
  );

  test('the act tool teaches the layer it can address', () async {
    // The forwarding test above catches a dropped argument; it cannot catch a
    // parameter an agent never learns exists. `layer` reached the plugin
    // action before it reached this schema, and in that window the native
    // layer was built, working, and unaskable.
    var act = (await connection.listTools()).tools.singleWhere(
      (tool) => tool.name == 'flutterware_act',
    );
    expect(
      '${act.inputSchema.properties!['layer']}',
      contains('native'),
      reason: 'the tool description is where an agent learns the layer exists',
    );
  });

  test('status reports every declared plugin, loaded', () async {
    var result = await connection.callTool(
      CallToolRequest(name: 'flutterware_status'),
    );
    var payload = _decode(result);

    var plugins = (payload['plugins']! as List).cast<Map<String, Object?>>();
    expect(plugins.map((p) => p['id']), _declaredPlugins);
    // An MCP call starts cold, so a status that reported only cached state
    // would say "not computed" for every package on every call — the config
    // file read back rather than an answer. Both cores load first.
    expect(
      jsonEncode(payload),
      isNot(contains('not computed')),
      reason: 'every declared package is loaded, or says why it could not be',
    );
  });

  test('a plugin with no core is reported, not omitted', () async {
    // Both real plugins have cores now, so this needs a build that lacks one.
    // The behaviour still matters: a status that silently skipped a declared
    // plugin would read as "this project has fewer plugins than it does".
    var toServer = StreamController<String>();
    var toClient = StreamController<String>();
    FlutterwareMcpServer(
      StreamChannel<String>(toServer.stream, toClient.sink),
      workingDirectory: Directory(findRepoRoot('..')!),
      registry: PluginCoreRegistry(),
    );
    var bare = MCPClient(Implementation(name: 'bare', version: '1.0.0'));
    var bareConnection = bare.connectServer(
      StreamChannel<String>(toClient.stream, toServer.sink),
    );
    await bareConnection.initialize(
      InitializeRequest(
        protocolVersion: ProtocolVersion.latestSupported,
        capabilities: bare.capabilities,
        clientInfo: bare.implementation,
      ),
    );
    bareConnection.notifyInitialized();

    var payload = _decode(
      await bareConnection.callTool(
        CallToolRequest(name: 'flutterware_status'),
      ),
    );
    var plugins = (payload['plugins']! as List).cast<Map<String, Object?>>();
    // One per declaration, whatever the config declares — a registry with
    // nothing in it must not shrink the list, which is the whole point.
    expect(plugins, hasLength(_declaredPlugins.length));
    for (var plugin in plugins) {
      expect(
        (plugin['status']! as Map)['message'],
        contains('no implementation'),
      );
    }

    await bareConnection.shutdown();
    await toServer.close();
    await toClient.close();
  });

  group('what a reply does not repeat', () {
    // Every byte here is read by a model, and an action declaration is static:
    // the same list, in every reply, for the whole session. `flutterware_actions`
    // serves it once. Measured before this rule existed: 77% of a status and 94%
    // of a screenshot's reply were declarations, and an agent iterating on a
    // widget paid the second on every edit.

    test(
      'status describes the project, not what it can be told to do',
      () async {
        var payload = _decode(
          await connection.callTool(
            CallToolRequest(name: 'flutterware_status'),
          ),
        );
        var plugins = (payload['plugins']! as List)
            .cast<Map<String, Object?>>();
        expect(plugins, isNotEmpty);
        for (var plugin in plugins) {
          expect(
            plugin,
            isNot(contains('actions')),
            reason: '${plugin['id']} repeated its declarations into a status',
          );
        }
        // What a status is actually for is still there.
        expect(plugins.map((p) => p['id']), _declaredPlugins);
        expect(plugins.every((p) => p.containsKey('status')), isTrue);
      },
    );

    test(
      'the report after an invoke carries state, not declarations',
      () async {
        var payload = _decode(
          await connection.callTool(
            CallToolRequest(
              name: 'flutterware_invoke',
              arguments: {'plugin': 'dependencies', 'action': 'list'},
            ),
          ),
        );
        var report = payload['report']! as Map<String, Object?>;
        expect(report, isNot(contains('actions')));
        // The point of sending it at all: what changed.
        expect(report, contains('status'));
      },
    );

    test(
      'the projection after an invoke is capped, and brief drops it',
      () async {
        // The inventory is not what changed, and its rows are the expensive
        // kind: each carries a `fw://` address the result beside it does not. A
        // 63-scenario `run` with `steps: none` came back 50KB and blew the MCP
        // result limit — an 18KB result under a 34KB re-listing of scenarios
        // nobody had asked to see.
        Future<Map<String, Object?>> invoke({bool? brief}) async => _decode(
          await connection.callTool(
            CallToolRequest(
              name: 'flutterware_invoke',
              arguments: {
                'plugin': 'dependencies',
                'action': 'list',
                'brief': ?brief,
              },
            ),
          ),
        );

        var full = await invoke();
        var report = full['report']! as Map<String, Object?>;
        expect(report, contains('view'));
        for (var row in _rowsIn(report['view'])) {
          expect(
            row,
            lessThanOrEqualTo(10),
            reason:
                'the status tool caps at 10 and this one did not cap at all',
          );
        }

        var brief =
            (await invoke(brief: true))['report']! as Map<String, Object?>;
        expect(brief, isNot(contains('view')));
        // What a report is actually for survives the cut.
        expect(brief, contains('status'));
      },
    );

    test('an invoke warms the core its report is read from', () async {
      var runDir = Directory.systemTemp.createTempSync('fw-mcp-invoke-');
      RunCore.runDirProvider = () => runDir.path;
      addTearDown(() {
        RunCore.runDirProvider = flutterwareRunDir;
        runDir.deleteSync(recursive: true);
      });
      var payload = _decode(
        await connection.callTool(
          CallToolRequest(
            name: 'flutterware_invoke',
            arguments: {'plugin': 'run', 'action': 'apps'},
          ),
        ),
      );
      // The consumer symptom: a correct result beside a report still saying
      // "Not scanned yet." — every MCP call builds a fresh session, so a
      // report read without a load first is of a core that has seen nothing.
      expect('${payload['report']}', isNot(contains('Not scanned yet.')));
    });

    /// A consumer stopped their stack one evening; the next afternoon the
    /// brief status still answered `up` in a good tone, and the one row saying
    /// when that was read is in the view, which brief drops. An old reading
    /// is checked again first, and one whose check does not come back in time
    /// carries its age on the status line itself.
    test('an old stack reading says its age in the brief status', () async {
      var runDir = Directory.systemTemp.createTempSync('fw-mcp-stack-');
      DevStackCore.runDirProvider = () => runDir.path;
      DevStackCore.recheckWithin = Duration.zero;
      addTearDown(() {
        DevStackCore.runDirProvider = flutterwareRunDir;
        DevStackCore.recheckWithin = const Duration(seconds: 5);
        runDir.deleteSync(recursive: true);
      });
      Future<Map<String, Object?>> status() async => _decode(
        await connection.callTool(
          CallToolRequest(
            name: 'flutterware_status',
            arguments: {'plugin': 'dev_stack', 'brief': true},
          ),
        ),
      );
      // The cache is keyed by the worktree the session answers about, and the
      // reply says which that is. Every call builds a fresh session, so the
      // second one loads what this writes.
      var root = (await status())['root']! as String;
      File(stackCachePath(runDir.path, root)).writeAsStringSync(
        jsonEncode({
          'services': {
            'server': {
              'state': 'up',
              'checkedAt': DateTime.now()
                  .subtract(const Duration(hours: 16))
                  .toIso8601String(),
            },
          },
        }),
      );

      var plugin = ((await status())['plugins']! as List)
          .cast<Map<String, Object?>>()
          .single;
      expect(plugin, isNot(contains('view')));
      expect(plugin['status'], {'tone': 'neutral', 'message': 'up · 16h ago'});
    });

    test('and the declarations are still one tool away', () async {
      var payload = _decode(
        await connection.callTool(CallToolRequest(name: 'flutterware_actions')),
      );
      var plugins = (payload['plugins']! as List).cast<Map<String, Object?>>();
      expect(plugins.every((p) => p.containsKey('actions')), isTrue);
    });

    /// The instructions say to start here, so every session pays it. The
    /// panel projection is the inventory and the inventory is nine tenths of
    /// the reply — measured on this repo at 19.2k of 21.7k characters, most of
    /// it rows naming every dependency of every package. `brief` answers the
    /// question the first call is actually asking — which plugins are there and
    /// which are unhappy — and each plugin's own actions still serve the rest.
    test('brief keeps the status lines and drops the inventory', () async {
      var full = _text(
        await connection.callTool(CallToolRequest(name: 'flutterware_status')),
      );
      var brief = _text(
        await connection.callTool(
          CallToolRequest(
            name: 'flutterware_status',
            arguments: {'brief': true},
          ),
        ),
      );

      expect(brief.length, lessThan(full.length ~/ 2));
      var plugins = ((jsonDecode(brief) as Map)['plugins']! as List)
          .cast<Map<String, Object?>>();
      expect(plugins, isNotEmpty);
      expect(
        plugins.every((p) => !p.containsKey('view')),
        isTrue,
        reason: 'the projection is what brief drops',
      );
      expect(
        plugins.every((p) => p.containsKey('status')),
        isTrue,
        reason: 'and the status line is what it keeps',
      );
    });

    test(
      'naming a plugin answers that one, and refuses an unknown one',
      () async {
        var one = _text(
          await connection.callTool(
            CallToolRequest(
              name: 'flutterware_status',
              arguments: {'plugin': 'previews'},
            ),
          ),
        );
        var plugins = ((jsonDecode(one) as Map)['plugins']! as List)
            .cast<Map>();
        expect(plugins, hasLength(1));
        expect(plugins.single['id'], 'flutterware.previews');

        var missing = await connection.callTool(
          CallToolRequest(
            name: 'flutterware_status',
            arguments: {'plugin': 'nope'},
          ),
        );
        expect(missing.isError, isTrue);
      },
    );

    test('replies are compact — indentation is bytes no model reads', () async {
      var text = _text(
        await connection.callTool(CallToolRequest(name: 'flutterware_status')),
      );
      expect(
        text,
        isNot(contains('\n')),
        reason:
            'Pretty-printing was 39% of a status and 47% of an actions reply. '
            '`fw --json` keeps its indentation; that one is read by a person.',
      );
    });
  });

  test('actions lists what can be invoked, with parameters', () async {
    var payload = _decode(
      await connection.callTool(CallToolRequest(name: 'flutterware_actions')),
    );
    var dependencies = (payload['plugins']! as List)
        .cast<Map<String, Object?>>()
        .firstWhere((p) => p['id'] == 'flutterware.dependencies');
    expect(
      (dependencies['actions']! as List).cast<Map<String, Object?>>().map(
        (a) => a['id'],
      ),
      ['list'],
    );
  });

  test('invoke runs the action and returns the report with it', () async {
    var payload = _decode(
      await connection.callTool(
        CallToolRequest(
          name: 'flutterware_invoke',
          arguments: {'plugin': 'dependencies', 'action': 'list'},
        ),
      ),
    );
    expect(payload['plugin'], 'flutterware.dependencies');
    expect(payload['action'], 'list');
    // Saves the agent a second round-trip to see what changed.
    expect(payload['report'], isA<Map<String, Object?>>());
  });

  group('errors come back as tool results, not protocol failures', () {
    test('unknown plugin', () async {
      var result = await connection.callTool(
        CallToolRequest(
          name: 'flutterware_invoke',
          arguments: {'plugin': 'nope', 'action': 'list'},
        ),
      );
      expect(result.isError, isTrue);
      expect(_text(result), contains('No plugin "nope"'));
      // The recovery path is in the message: it says what *is* declared.
      expect(_text(result), contains('flutterware.dependencies'));
    });

    test('unknown action', () async {
      var result = await connection.callTool(
        CallToolRequest(
          name: 'flutterware_invoke',
          arguments: {'plugin': 'dependencies', 'action': 'not-an-action'},
        ),
      );
      expect(result.isError, isTrue);
      expect(_text(result), contains('unknown action'));
      // Like every other refusal on this surface, it names what *is* there —
      // this was the one that did not, and it is the one a caller reaches by
      // guessing at a name.
      expect(_text(result), contains('list'));
    });

    test('missing required argument', () async {
      var result = await connection.callTool(
        CallToolRequest(
          name: 'flutterware_invoke',
          arguments: {'plugin': 'dependencies'},
        ),
      );
      expect(result.isError, isTrue);
    });
  });

  group('fw mcp', () {
    // The command is how a client reaches any of the above. `app/bin/mcp.dart`
    // only exists inside a checkout, so a server nobody can spawn is a server
    // that is not there.
    test('serves, rather than reporting an unknown command', () async {
      var served = false;
      var err = StringBuffer();
      var exit = await FwCli(
        openSession: () => throw StateError('mcp opens no session of its own'),
        out: StringBuffer(),
        err: err,
        serveMcp: () async => served = true,
      ).run(['mcp']);

      expect(served, isTrue);
      expect(exit, 0);
      expect(err.toString(), isEmpty);
    });

    test('writes nothing to stdout — that is the wire', () async {
      var out = StringBuffer();
      await FwCli(
        openSession: () => throw StateError('mcp opens no session of its own'),
        out: out,
        err: StringBuffer(),
        serveMcp: () async {},
      ).run(['mcp']);

      expect(out.toString(), isEmpty);
    });
  });

  /// A server is `exec`'d once and answers out of the code it was built from,
  /// while the project under it can be upgraded or switched to a path
  /// dependency at any point. A consumer met the two disagreeing: the server
  /// called a newly-added plugin "declared with no implementation" while `fw`
  /// in the same worktree listed it, and the message pointed at
  /// `tool/flutterware.dart`, which was the one file that was right.
  group('a server older than the project says so', () {
    /// A project rooted at [directory] resolving flutterware to [version],
    /// plus one unrelated package to be moved around independently.
    void resolve(
      Directory directory,
      String version, {
      String at = '.',
      String other = '1.0.0',
    }) {
      File(p.join(directory.path, at, '.dart_tool', 'package_config.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'configVersion': 2,
            'packages': [
              {
                'name': 'collection',
                'rootUri': 'file:///pub/collection-$other',
              },
              {
                'name': 'flutterware',
                'rootUri': 'file:///pub/flutterware-$version',
              },
            ],
          }),
        );
    }

    test('reads what flutterware resolved to, or nothing at all', () {
      var directory = Directory.systemTemp.createTempSync('fw_res');
      addTearDown(() => directory.deleteSync(recursive: true));

      expect(FlutterwareMcpServer.resolvedFlutterware(directory.path), isNull);

      resolve(directory, '0.5.2');
      expect(
        FlutterwareMcpServer.resolvedFlutterware(directory.path),
        contains('flutterware-0.5.2'),
      );
    });

    // The false positive that would have made this unreadable: an IDE runs
    // `pub get` whenever a pubspec is saved, and a rebase moves one. Neither
    // makes the server stale, and a note nobody can dismiss on every reply for
    // the rest of a session is worse than no note.
    test('an unrelated dependency moving is not staleness', () {
      var directory = Directory.systemTemp.createTempSync('fw_res');
      addTearDown(() => directory.deleteSync(recursive: true));

      resolve(directory, '0.5.2');
      var seen = FlutterwareMcpServer.resolvedFlutterware(directory.path)!;
      resolve(directory, '0.5.2', other: '2.0.0');
      var after = FlutterwareMcpServer.resolvedFlutterware(directory.path)!;

      expect(
        FlutterwareMcpServer.staleResolutionNote(seen: seen, resolved: after),
        isNull,
      );
    });

    test('flutterware itself moving is', () {
      var directory = Directory.systemTemp.createTempSync('fw_res');
      addTearDown(() => directory.deleteSync(recursive: true));

      resolve(directory, '0.5.2');
      var seen = FlutterwareMcpServer.resolvedFlutterware(directory.path)!;
      resolve(directory, '0.5.3');
      var after = FlutterwareMcpServer.resolvedFlutterware(directory.path)!;

      var note = FlutterwareMcpServer.staleResolutionNote(
        seen: seen,
        resolved: after,
      );
      expect(note, isNotNull);
      expect(note, contains(flutterwareVersion));
      expect(note, contains('no implementation'));
      expect(note, contains('reconnect'));
    });

    // A repo may keep `tool/flutterware.dart` at the top and its app in a
    // subdirectory, so the root is not always a package. Looking only there
    // made the whole check a silent no-op in exactly those projects.
    test('finds the resolution when the root is not the package', () {
      var directory = Directory.systemTemp.createTempSync('fw_res');
      addTearDown(() => directory.deleteSync(recursive: true));
      File(p.join(directory.path, 'my_app', 'pubspec.yaml'))
          .createSync(recursive: true);
      resolve(directory, '0.5.2', at: 'my_app');

      expect(
        FlutterwareMcpServer.resolvedFlutterware(directory.path),
        contains('flutterware-0.5.2'),
      );
    });

    // pub writes a path dependency relative to the config file. Compared as
    // written, two checkouts at different depths naming one tree disagree,
    // and two at the same depth naming different trees agree.
    test('a path dependency compares by the tree it names', () {
      var directory = Directory.systemTemp.createTempSync('fw_res');
      addTearDown(() => directory.deleteSync(recursive: true));
      void resolvePath(String at, String rootUri) =>
          File(p.join(directory.path, at, '.dart_tool', 'package_config.json'))
            ..createSync(recursive: true)
            ..writeAsStringSync(
              jsonEncode({
                'configVersion': 2,
                'packages': [
                  {'name': 'flutterware', 'rootUri': rootUri},
                ],
              }),
            );
      resolvePath('main', '../../flutterware');
      resolvePath(p.join('worktrees', 'feature'), '../../../flutterware');
      resolvePath('other', '../flutterware');

      String resolved(String at) =>
          FlutterwareMcpServer.resolvedFlutterware(p.join(directory.path, at))!;
      expect(resolved('main'), resolved(p.join('worktrees', 'feature')));
      expect(resolved('main'), isNot(resolved('other')));
    });

    // Reconnecting is no cure when the client starts the server in another
    // checkout: the next one is built there again.
    test('a server answering about another checkout names the one it was '
        'built in', () {
      var note = FlutterwareMcpServer.staleResolutionNote(
        seen: 'flutterware=file:///pub/flutterware-0.5.2',
        resolved: 'flutterware=file:///pub/flutterware-0.5.3',
        startedIn: '/src/main',
      );
      expect(note, contains('/src/main'));
      expect(note, contains('no implementation'));
      expect(note, isNot(contains('reconnect the MCP client')));
    });

    // The note is appended to a result somebody else built, and rebuilding
    // one field at a time is how the rest go missing.
    test('appending the note keeps everything else the result carried', () {
      var noted = FlutterwareMcpServer.withNote(
        CallToolResult(
          content: [TextContent(text: 'the answer')],
          structuredContent: {'plugins': 3},
          isError: true,
        ),
        'stale',
      );

      expect(noted.structuredContent, {'plugins': 3});
      expect(noted.isError, isTrue);
      expect((noted.content.first as TextContent).text, 'the answer');
      expect((noted.content.last as TextContent).text, 'stale');
    });

    test('half a file being written is not an answer', () {
      var directory = Directory.systemTemp.createTempSync('fw_res');
      addTearDown(() => directory.deleteSync(recursive: true));
      File(p.join(directory.path, '.dart_tool', 'package_config.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{"configVersion": 2, "packa');

      expect(FlutterwareMcpServer.resolvedFlutterware(directory.path), isNull);
    });
  });

  group('a picture reaches a model as images', () {
    late Directory root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('fw_images');
      for (var name in ['whole.png', 'whole.page-1.png', 'whole.page-2.png']) {
        File(p.join(root.path, name)).writeAsBytesSync(utf8.encode(name));
      }
    });
    tearDown(() => root.deleteSync(recursive: true));

    Artifact picture({Map<String, Object?> meta = const {}}) => Artifact(
      kind: Artifact.png,
      address: Address.parse('fw://previews/entry'),
      path: 'whole.png',
      meta: meta,
    );
    List<String> sent(List<ImageContent> images) => [
      for (var image in images) utf8.decode(base64Decode(image.data)),
    ];

    test('one picture is one image', () {
      expect(sent(FlutterwareMcpServer.imagesOf(picture(), root: root.path)), [
        'whole.png',
      ]);
    });

    test('a picture with pages is sent as its pages, in order', () {
      // The whole one is too tall to read once a model has been shown it.
      expect(
        sent(
          FlutterwareMcpServer.imagesOf(
            picture(
              meta: {
                'pages': ['whole.page-1.png', 'whole.page-2.png'],
              },
            ),
            root: root.path,
          ),
        ),
        ['whole.page-1.png', 'whole.page-2.png'],
      );
    });

    test('what is not a picture, or is gone, sends nothing', () {
      expect(
        FlutterwareMcpServer.imagesOf(
          Artifact(
            kind: Artifact.json,
            address: Address.parse('fw://previews/entry'),
            path: 'whole.png',
          ),
          root: root.path,
        ),
        isEmpty,
      );
      File(p.join(root.path, 'whole.png')).deleteSync();
      expect(
        FlutterwareMcpServer.imagesOf(picture(), root: root.path),
        isEmpty,
      );
    });
  });

  // A client starts a project's servers where its config lives, which is not
  // always where its session works: measured, a session in a linked worktree
  // had them started in the main checkout, and every answer described a tree
  // nobody was editing. The client's roots say which checkout it works in.
  group('the project is the checkout the client says it works in', () {
    Future<Map<String, Object?>> status(ServerConnection connection) async =>
        _decode(
          await connection.callTool(
            CallToolRequest(name: 'flutterware_status'),
          ),
        );

    Future<ServerConnection> connect(
      MCPClient client, {
      required String startedIn,
      FlutterSdkPath? flutterSdk,
    }) async {
      var toServer = StreamController<String>();
      var toClient = StreamController<String>();
      FlutterwareMcpServer(
        StreamChannel<String>(toServer.stream, toClient.sink),
        workingDirectory: Directory(startedIn),
        registry: PluginCoreRegistry(),
        flutterSdk: flutterSdk,
      );
      var connection = client.connectServer(
        StreamChannel<String>(toClient.stream, toServer.sink),
      );
      await connection.initialize(
        InitializeRequest(
          protocolVersion: ProtocolVersion.latestSupported,
          capabilities: client.capabilities,
          clientInfo: client.implementation,
        ),
      );
      connection.notifyInitialized();
      addTearDown(() async {
        await connection.shutdown();
        await toServer.close();
        await toClient.close();
      });
      return connection;
    }

    /// A repository with one linked worktree on branch `feature`, beside the
    /// main checkout or, when [nested], inside it.
    ({String main, String linked}) repository({bool nested = false}) {
      var base = Directory.systemTemp.createTempSync('fw_roots');
      addTearDown(() => base.deleteSync(recursive: true));
      var main = p.join(base.resolveSymbolicLinksSync(), 'main');
      var linked = nested
          ? p.join(main, '.worktrees', 'linked')
          : p.join(base.resolveSymbolicLinksSync(), 'linked');
      Directory(main).createSync();
      void git(List<String> arguments) {
        var result = Process.runSync('git', [
          '-c',
          'user.name=test',
          '-c',
          'user.email=test@example.com',
          '-c',
          'commit.gpgsign=false',
          '-c',
          'core.hooksPath=/dev/null',
          ...arguments,
        ], workingDirectory: main);
        expect(result.exitCode, 0, reason: '${result.stderr}');
      }

      git(['init', '-q', '-b', 'main']);
      git(['commit', '-q', '--allow-empty', '-m', 'start']);
      git(['worktree', 'add', '-q', '-b', 'feature', linked]);
      return (main: main, linked: linked);
    }

    Root rootAt(String path) => Root(uri: Uri.directory(path).toString());

    test('a linked worktree the client works in beats the checkout the '
        'server was started in', () async {
      var repo = repository();
      var client = _RootsClient()
        ..addRoot(rootAt(repo.linked))
        ..addRoot(rootAt(repo.main));
      var payload = await status(await connect(client, startedIn: repo.main));

      expect(payload['root'], repo.linked);
      expect(payload['worktree'], 'feature');
    });

    test('a linked worktree inside the main checkout is found too', () async {
      var repo = repository(nested: true);
      var client = _RootsClient()..addRoot(rootAt(repo.linked));
      var payload = await status(await connect(client, startedIn: repo.main));

      expect(payload['root'], repo.linked);
      expect(payload['worktree'], 'feature');
    });

    // A client lists every directory its session may touch, and the server
    // was started for one project. Another one among the roots — even one
    // with a tool/flutterware.dart — is not it.
    test('another repository among the roots is passed over', () async {
      var repo = repository();
      var client = _RootsClient()..addRoot(rootAt(findRepoRoot('..')!));
      var payload = await status(await connect(client, startedIn: repo.main));

      expect(payload['root'], repo.main);
    });

    test('roots that change are followed', () async {
      var repo = repository();
      var client = _RootsClient();
      var connection = await connect(client, startedIn: repo.main);
      expect((await status(connection))['root'], repo.main);

      client.addRoot(rootAt(repo.linked));
      await pumpEventQueue();

      expect((await status(connection))['root'], repo.linked);
    });

    // Measured on a session launched in a main checkout: after it entered a
    // worktree, the client sent no `roots/list_changed`, and a fresh
    // `roots/list` named the worktree. A server that waited for the
    // notification answered every later call about the checkout it had left.
    test('roots that change without a notification are followed', () async {
      var repo = repository(nested: true);
      var client = _RootsClient()..addRoot(rootAt(repo.main));
      var connection = await connect(client, startedIn: repo.main);
      var before = await connection.callTool(
        CallToolRequest(name: 'flutterware_status'),
      );
      expect(_decode(before)['root'], repo.main);
      expect(
        _checkoutNote(before),
        isNull,
        reason: 'the checkout the session was launched in needs no line',
      );

      client.moveSilently([rootAt(repo.linked)]);

      var after = await connection.callTool(
        CallToolRequest(name: 'flutterware_status'),
      );
      expect(_decode(after)['root'], repo.linked);
      expect(_decode(after)['worktree'], 'feature');
      expect(
        _checkoutNote(after),
        allOf(
          contains(repo.linked),
          contains('branch feature'),
          contains('launched in the checkout at ${repo.main}'),
        ),
        reason: 'a reply about another checkout says so where it is read',
      );
    });

    // Measured: a server started in the main checkout, a session in a
    // worktree whose branch moves Flutter. Launching its app ran pub on the
    // main checkout's Flutter, which the worktree's pubspec refuses.
    group('a worktree that pins another Flutter', () {
      late String versions;

      setUp(() {
        var base = Directory.systemTemp.createTempSync('fw_versions');
        addTearDown(() => base.deleteSync(recursive: true));
        versions = p.join(base.resolveSymbolicLinksSync(), 'versions');
      });

      /// A Flutter installed as fvm installs one, beside the others.
      FlutterSdkPath install(String version) {
        var at = p.join(versions, version);
        for (var name in ['flutter', 'dart']) {
          File(p.join(at, 'bin', name)).createSync(recursive: true);
        }
        File(p.join(at, 'bin', 'cache', 'flutter.version.json'))
          ..createSync(recursive: true)
          ..writeAsStringSync(jsonEncode({'frameworkVersion': version}));
        return FlutterSdkPath(at);
      }

      ({String main, String linked}) pinned() {
        var repo = repository();
        File(p.join(repo.main, '.fvmrc'))
            .writeAsStringSync('{"flutter": "1.0.0"}');
        File(p.join(repo.linked, '.fvmrc'))
            .writeAsStringSync('{"flutter": "2.0.0"}');
        return repo;
      }

      List<String> texts(CallToolResult result) => [
        for (var content in result.content)
          if (content.isText) (content as TextContent).text,
      ];

      test('runs on it, installed beside the one the server runs on', () async {
        var repo = pinned();
        var running = install('1.0.0');
        install('2.0.0');
        var client = _RootsClient()..addRoot(rootAt(repo.linked));
        var connection = await connect(
          client,
          startedIn: repo.main,
          flutterSdk: running,
        );

        var result = await connection.callTool(
          CallToolRequest(name: 'flutterware_status'),
        );

        expect(_decode(result)['root'], repo.linked);
        expect(_decode(result)['flutter'], '2.0.0');
        expect(texts(result).join('\n'), isNot(contains('pins Flutter')));
      });

      test('the main checkout stays on the one the server runs on', () async {
        var repo = pinned();
        var running = install('1.0.0');
        install('2.0.0');
        var client = _RootsClient()..addRoot(rootAt(repo.main));
        var connection = await connect(
          client,
          startedIn: repo.main,
          flutterSdk: running,
        );

        var result = await connection.callTool(
          CallToolRequest(name: 'flutterware_status'),
        );

        expect(_decode(result)['flutter'], '1.0.0');
      });

      test('not installed, runs on the one the server runs on, and says what '
          'to install where', () async {
        var repo = pinned();
        var running = install('1.0.0');
        var client = _RootsClient()..addRoot(rootAt(repo.linked));
        var connection = await connect(
          client,
          startedIn: repo.main,
          flutterSdk: running,
        );

        var result = await connection.callTool(
          CallToolRequest(name: 'flutterware_status'),
        );

        expect(_decode(result)['flutter'], '1.0.0');
        expect(
          texts(result).first,
          'This checkout pins Flutter 2.0.0 in .fvmrc, and flutterware runs '
          'on Flutter 1.0.0, with no Flutter 2.0.0 installed beside it in '
          '$versions. This answer ran on Flutter 1.0.0. Install Flutter '
          '2.0.0 there (`fvm install 2.0.0`), and the next call runs on it.',
        );
      });
    });

    test('a client that does not answer is waited on once', () async {
      FlutterwareMcpServer.rootsTimeout = const Duration(seconds: 2);
      addTearDown(
        () => FlutterwareMcpServer.rootsTimeout = const Duration(seconds: 5),
      );
      var repo = repository();
      var connection = await connect(
        _UnansweringClient(),
        startedIn: repo.main,
      );

      var first = Stopwatch()..start();
      var answer = await connection.callTool(
        CallToolRequest(name: 'flutterware_status'),
      );
      expect(first.elapsed, greaterThanOrEqualTo(const Duration(seconds: 2)));
      expect(_decode(answer)['root'], repo.main);
      expect(
        _checkoutNote(answer),
        contains('the client named no checkout of this repository'),
      );

      var second = Stopwatch()..start();
      await connection.callTool(CallToolRequest(name: 'flutterware_status'));
      expect(
        second.elapsed,
        lessThan(const Duration(seconds: 2)),
        reason: 'every call would cost the whole timeout otherwise',
      );
    });

    test(
      'a client that lists no roots is told which checkout answered',
      () async {
        // The suite's own client keeps no roots, so every reply it gets says.
        var result = await connection.callTool(
          CallToolRequest(name: 'flutterware_status'),
        );
        expect(
          _checkoutNote(result),
          allOf(
            contains('where this MCP server was started'),
            contains('pass `worktree`'),
          ),
        );
      },
    );

    group('a call can name its checkout', () {
      Future<CallToolResult> call(
        ServerConnection connection,
        String tool,
        Map<String, Object?> arguments,
      ) => connection.callTool(
        CallToolRequest(name: tool, arguments: arguments),
      );

      test('by branch, by name or by path', () async {
        var repo = repository(nested: true);
        var client = _RootsClient()..addRoot(rootAt(repo.main));
        var connection = await connect(client, startedIn: repo.main);

        for (var named in [
          'feature',
          'linked',
          repo.linked,
          p.join(repo.linked, 'lib'),
        ]) {
          if (named.endsWith('lib')) Directory(named).createSync();
          var result = await call(connection, 'flutterware_status', {
            'worktree': named,
          });
          expect(_decode(result)['root'], repo.linked, reason: named);
          expect(
            _checkoutNote(result),
            allOf(contains(repo.linked), contains('as `worktree` asked')),
            reason: named,
          );
        }

        // The main checkout is `~`, as it is everywhere else.
        var main = await call(connection, 'flutterware_status', {
          'worktree': '~',
        });
        expect(_decode(main)['root'], repo.main);
        expect(
          _checkoutNote(main),
          isNull,
          reason: 'the checkout the session was launched in needs no line',
        );
      });

      test('over what the roots say', () async {
        var repo = repository();
        var client = _RootsClient()..addRoot(rootAt(repo.linked));
        var connection = await connect(client, startedIn: repo.linked);
        var result = await call(connection, 'flutterware_status', {
          'worktree': 'main',
        });
        expect(_decode(result)['root'], repo.main);
        expect(_checkoutNote(result), contains(repo.main));
      });

      test('on actions, invoke and review too', () async {
        var repo = repository();
        var connection = await connect(_RootsClient(), startedIn: repo.main);
        for (var (tool, arguments) in [
          ('flutterware_actions', <String, Object?>{}),
          // No plugin is declared in this repository, so the call is refused
          // — and the refusal still says which checkout refused it.
          ('flutterware_invoke', {'plugin': 'run', 'action': 'apps'}),
          ('flutterware_review', <String, Object?>{}),
        ]) {
          var result = await call(connection, tool, {
            ...arguments,
            'worktree': 'feature',
          });
          expect(
            _checkoutNote(result),
            allOf(contains(repo.linked), contains('as `worktree` asked')),
            reason: tool,
          );
        }
      });

      test('and one that is not a checkout is refused, naming them', () async {
        var repo = repository();
        var connection = await connect(_RootsClient(), startedIn: repo.main);
        for (var (tool, arguments) in [
          ('flutterware_status', <String, Object?>{}),
          ('flutterware_actions', <String, Object?>{}),
          ('flutterware_invoke', {'plugin': 'run', 'action': 'apps'}),
          ('flutterware_review', <String, Object?>{}),
        ]) {
          // A relative path is a typo waiting to land in some checkout, so it
          // is not resolved against anything.
          for (var named in ['nope', '../linked', p.join(repo.main, 'gone')]) {
            var result = await call(connection, tool, {
              ...arguments,
              'worktree': named,
            });
            expect(result.isError, isTrue, reason: '$tool $named');
            expect(
              _text(result),
              allOf(
                contains('No checkout of this repository is called "$named"'),
                contains(repo.main),
                contains(repo.linked),
                contains('branch feature'),
              ),
              reason: '$tool $named',
            );
          }
        }
      });

      test('but flutterware_act keeps its own meaning of it', () async {
        // There it picks which run to drive, among the repository's; a
        // checkout with no run is the run plugin's refusal, not this one.
        var runDir = Directory.systemTemp.createTempSync('fw-mcp-act-');
        RunCore.runDirProvider = () => runDir.path;
        addTearDown(() {
          RunCore.runDirProvider = flutterwareRunDir;
          runDir.deleteSync(recursive: true);
        });
        // This repository, because the run plugin is declared here.
        var result = await call(connection, 'flutterware_act', {
          'verb': 'observe',
          'worktree': 'nope',
        });
        expect(result.isError, isTrue);
        expect(
          _text(result),
          contains('Nothing is running from worktree "nope"'),
        );
      });
    });

    group('which checkout a root names', () {
      // Built rather than written, so the Windows run reads them its own way.
      String at(String path) => p.joinAll([p.separator, ...path.split('/')]);
      var checkouts = [at('repo/main'), at('worktrees/feature')];

      String? checkoutIn(List<String> roots, {String start = 'repo/main'}) =>
          FlutterwareMcpServer.checkoutIn(
            roots: [for (var root in roots) at(root)],
            start: at(start),
            checkouts: checkouts,
          );

      // A repository can keep its tool/flutterware.dart below the top, and
      // the server was started there: the other checkout has it in the same
      // place.
      test('the same place in the other checkout', () {
        expect(
          checkoutIn(['worktrees/feature'], start: 'repo/main/app'),
          at('worktrees/feature/app'),
        );
      });

      test('a root inside a checkout names that checkout', () {
        expect(checkoutIn(['worktrees/feature/lib']), at('worktrees/feature'));
      });

      test("between two checkouts, the client's order decides", () {
        expect(checkoutIn(['repo/main', 'worktrees/feature']), at('repo/main'));
      });

      test('a start in none of the checkouts takes no root', () {
        expect(checkoutIn(['worktrees/feature'], start: 'elsewhere'), isNull);
      });

      // Git lists the main checkout first, and a worktree inside it is also
      // inside the main checkout's directory.
      group('with worktrees inside the main checkout', () {
        var nested = [at('repo/main'), at('repo/main/.worktrees/feature')];

        String? nestedIn(List<String> roots, {String start = 'repo/main'}) =>
            FlutterwareMcpServer.checkoutIn(
              roots: [for (var root in roots) at(root)],
              start: at(start),
              checkouts: nested,
            );

        test('a root in the nested worktree names it', () {
          expect(
            nestedIn(['repo/main/.worktrees/feature/lib']),
            at('repo/main/.worktrees/feature'),
          );
        });

        test('the same place in the nested worktree', () {
          expect(
            nestedIn(['repo/main/.worktrees/feature'], start: 'repo/main/app'),
            at('repo/main/.worktrees/feature/app'),
          );
        });

        test('a server started in the nested worktree finds the main one', () {
          expect(
            nestedIn(['repo/main'], start: 'repo/main/.worktrees/feature/app'),
            at('repo/main/app'),
          );
        });
      });
    });
  });
}

/// A client that lists its roots in the order they were added.
///
/// The mixin keeps them in a hash set, whose order moves with the roots'
/// names — and the order is the one thing the server reads a client's roots
/// for. The measured client lists the directory its session works in first;
/// with the set's order, the test asserting that passed or failed with the
/// name of its temp directory.
final class _RootsClient extends MCPClient with RootsSupport {
  _RootsClient()
    : super(Implementation(name: 'roots client', version: '1.0.0'));

  final _ordered = <Root>[];

  @override
  bool addRoot(Root root) {
    var added = super.addRoot(root);
    if (added) _ordered.add(root);
    return added;
  }

  /// Replaces every root without sending `roots/list_changed`, which is how
  /// the measured client moves a session into a worktree.
  void moveSilently(List<Root> roots) => _ordered
    ..clear()
    ..addAll(roots);

  @override
  FutureOr<ListRootsResult> handleListRoots([ListRootsRequest? request]) =>
      ListRootsResult(roots: List.of(_ordered));
}

/// A client that declares roots and never answers a listing.
final class _UnansweringClient extends MCPClient with RootsSupport {
  _UnansweringClient()
    : super(Implementation(name: 'unanswering client', version: '1.0.0'));

  @override
  FutureOr<ListRootsResult> handleListRoots([ListRootsRequest? request]) =>
      Completer<ListRootsResult>().future;
}

/// What a reply answered: its JSON when it has one, else all of its text.
///
/// Not simply the first block. A reply about a checkout other than the one
/// the client's session was launched in opens with a line saying which, and
/// so does every reply to a client that lists no roots, which the client
/// most of these tests drive is.
String _text(CallToolResult result) {
  var texts = [
    for (var content in result.content)
      if (content.isText) (content as TextContent).text,
  ];
  return texts.firstWhere(
    (text) => text.startsWith('{'),
    orElse: () => texts.join('\n'),
  );
}

/// The line a reply opens with to say which checkout it answered about, or
/// null when it opens with the answer.
String? _checkoutNote(CallToolResult result) {
  var first = result.content.first;
  if (!first.isText) return null;
  var text = (first as TextContent).text;
  return text.startsWith('Answered about ') ? text : null;
}

Map<String, Object?> _decode(CallToolResult result) =>
    jsonDecode(_text(result)) as Map<String, Object?>;

/// How long every list and table in a view projection is, nested included.
List<int> _rowsIn(Object? node) => switch (node) {
  List list => [for (var entry in list) ..._rowsIn(entry)],
  Map map => [
    for (var entry in map.entries) ...[
      if ((entry.key == 'items' || entry.key == 'rows') && entry.value is List)
        (entry.value as List).length,
      ..._rowsIn(entry.value),
    ],
  ],
  _ => const [],
};
