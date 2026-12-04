import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    await CBuilder.library(
      name: 'code_asset_library',
      assetName: 'code_asset_library.dart',
      sources: ['src/add.c'],
    ).run(input: input, output: output);
  });
}
