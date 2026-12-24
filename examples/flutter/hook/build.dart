import 'package:hooks/hooks.dart';
import 'package:swift_bridgegen/build.dart';

void main(List<String> arguments) async {
  await build(arguments, (input, output) async {
    await buildSwiftLibrary(
      input: input,
      output: output,
      packagePath: '../swift',
      product: 'BridgeDemo',
      assetName: 'src/bridge_demo.g.dart',
    );
  });
}
