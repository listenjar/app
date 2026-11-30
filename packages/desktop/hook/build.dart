import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

/// Compiles native/player_end.c for lib/player_end.dart.
void main(List<String> args) => build(args, (input, output) async {
  if (!input.config.buildCodeAssets) return;
  await CBuilder.library(
    name: 'player_end',
    assetName: 'player_end.dart',
    sources: ['native/player_end.c'],
  ).run(input: input, output: output);
});
