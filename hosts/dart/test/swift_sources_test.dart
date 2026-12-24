import 'dart:io';

import 'package:swift_bridgegen/src/swift_sources.dart';
import 'package:test/test.dart';

/// Needs `swift` in the PATH.
void main() {
  test('finds the sources of targets with their own folders', () async {
    final temporary = Directory.systemTemp.createTempSync('swift-sources');
    addTearDown(() => temporary.deleteSync(recursive: true));
    final root = Directory(temporary.resolveSymbolicLinksSync()).uri;
    void write(String path, String text) => File.fromUri(root.resolve(path))
      ..createSync(recursive: true)
      ..writeAsStringSync(text);

    write('app/Package.swift', '''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "App",
    dependencies: [.package(path: "../other")],
    targets: [
        .target(name: "Core", dependencies: [.product(name: "Other", package: "other")], path: "Core"),
        .target(name: "Plain"),
        .testTarget(name: "CoreTests", dependencies: ["Core"]),
    ]
)
''');
    write('app/Core/Deep/core.swift', 'let a = 1');
    write('app/Core/.hidden/x.swift', 'let a = 1');
    write('app/Sources/Plain/plain.swift', 'let a = 1');
    write('app/Tests/CoreTests/test.swift', 'let a = 1');
    write('app/Unused/unused.swift', 'let a = 1');
    write('other/Package.swift', '''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "other",
    products: [.library(name: "Other", targets: ["Other"])],
    targets: [.target(name: "Other", path: ".")]
)
''');
    write('other/other.swift', 'let a = 1');

    final files = await swiftSources(
      root.resolve('app/'),
      root.resolve('scratch/'),
      (arguments) async {
        final result = await Process.run('swift', arguments);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        return result.stdout as String;
      },
    );
    final paths = [
      for (final file in files)
        if (!file.path.endsWith('/')) file.path.substring(root.path.length),
    ];
    expect(
      paths,
      unorderedEquals([
        'app/Package.swift',
        'app/Core/Deep/core.swift',
        'app/Sources/Plain/plain.swift',
        'other/Package.swift',
        'other/other.swift',
      ]),
    );
  }, timeout: const Timeout(Duration(minutes: 3)));
}
