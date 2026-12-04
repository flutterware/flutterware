import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

/// [a] plus [b], from the library this package's hook builds, resolved by the
/// engine through the bundle's native-assets manifest.
@Native<Int32 Function(Int32, Int32)>(symbol: 'add')
external int addBound(int a, int b);

/// [a] plus [b], from the same library opened by path: the one the manifest
/// `flutter test` installs in `build/native_assets/<os>/` names. Some packages
/// find their library this way under a test instead of through `@Native`.
int addOpened(int a, int b) => _addOpened(a, b);

final _addOpened = DynamicLibrary.open(
  _installedPath(),
).lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>('add');

String _installedPath() {
  var manifest = File.fromUri(
    Directory.current.uri.resolve(
      'build/native_assets/${Platform.operatingSystem}/native_assets.json',
    ),
  );
  if (!manifest.existsSync()) {
    throw StateError('No native-assets manifest at ${manifest.path}');
  }
  var json = jsonDecode(manifest.readAsStringSync()) as Map<String, Object?>;
  var assets = json['native-assets'] as Map<String, Object?>?;
  var forTarget = assets?['${Abi.current()}'] as Map<String, Object?>?;
  var entry =
      forTarget?['package:code_asset_library/code_asset_library.dart']
          as List<Object?>?;
  if (entry case ['absolute', String path]) return path;
  throw StateError('${manifest.path} names no library for this package');
}
