/// Builds a Swift package in a build hook (`hook/build.dart`).
library;

import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

/// Builds the dynamic library [product] of the Swift package at [packagePath] and adds it as a code asset.
///
/// [assetName] is the path of the generated Dart file below `lib/`. Together with the package name it is the
/// `--dart-asset` of the generator.
///
/// Options in the `pubspec.yaml` of the app, below `hooks: user_defines: <package>:`
///
/// - `swift`: path of the `swift` command. Android needs a toolchain from swift.org with the same version as the
///   Swift SDK, not the one in Xcode.
/// - `swift_android_sdk`: name of the Swift SDK for Android, from `swift sdk list`.
/// - `swift_configuration`: `release` (default) or `debug`.
Future<void> buildSwiftLibrary({
  required BuildInput input,
  required BuildOutputBuilder output,
  required String packagePath,
  required String product,
  required String assetName,
}) async {
  if (!input.config.buildCodeAssets) return;
  final code = input.config.code;
  final package = input.packageRoot.resolve('$packagePath/');
  final target = await _target(input, code);
  final swift = _define(input, 'swift') ?? 'swift';
  final configuration = _define(input, 'swift_configuration') ?? 'release';
  final scratch = input.outputDirectoryShared.resolve(
    'swift-${target.triple}/',
  );
  final environment = {
    // SwiftPM needs a home folder for its caches. Hooks do not always get one.
    if (Platform.environment['HOME'] == null)
      'HOME': input.outputDirectoryShared.toFilePath(),
    ...target.environment,
  };

  final arguments = [
    'build',
    '--package-path',
    package.toFilePath(),
    '--scratch-path',
    scratch.toFilePath(),
    '--configuration',
    configuration,
    '--product',
    product,
    ...target.arguments,
  ];
  await _run(swift, arguments, environment);
  final folder = await _run(swift, [
    ...arguments,
    '--show-bin-path',
  ], environment);
  final fileName = code.targetOS.dylibFileName(product);
  final library = File.fromUri(
    Uri.directory(folder.trim().split('\n').last.trim()).resolve(fileName),
  );
  if (!library.existsSync()) {
    throw BuildError(
      message:
          'swift build did not make ${library.path}. '
          'Is "$product" a library product with "type: .dynamic"?',
    );
  }

  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: assetName,
      linkMode: DynamicLoadingBundled(),
      file: library.uri,
    ),
  );
  for (final file in target.libraries) {
    output.assets.code.add(
      CodeAsset(
        package: input.packageName,
        name: file.pathSegments.last,
        linkMode: DynamicLoadingBundled(),
        file: file,
      ),
    );
  }
  output.dependencies.addAll(
    await _sources(swift, package, scratch, environment),
  );
}

String? _define(BuildInput input, String name) =>
    input.userDefines[name] as String?;

final class _Target {
  _Target(
    this.triple, {
    this.arguments = const [],
    this.environment = const {},
    this.libraries = const [],
  });
  final String triple;
  final List<String> arguments;
  final Map<String, String> environment;

  /// Other libraries that the app must contain.
  final List<Uri> libraries;
}

Future<_Target> _target(BuildInput input, CodeConfig code) async {
  final architecture = switch ((code.targetOS, code.targetArchitecture)) {
    (OS.macOS || OS.iOS, Architecture.arm64) => 'arm64',
    (_, Architecture.arm64) => 'aarch64',
    (_, Architecture.x64) => 'x86_64',
    (_, final other) => throw UnsupportedError(
      'swift-bridgegen does not support $other on ${code.targetOS}',
    ),
  };
  // The Swift runtime goes into the library, so that the app needs no other files. The linker removes the
  // symbol table; the exported functions stay.
  const static = ['--static-swift-stdlib', '-Xlinker', '-s'];
  // Dart and Flutter write a longer install name into the library.
  const room = ['-Xlinker', '-headerpad_max_install_names'];
  switch (code.targetOS) {
    case OS.macOS:
      final triple =
          '$architecture-apple-macosx${_text(code.macOS.deploymentVersion)}';
      return _Target(triple, arguments: ['--triple', triple, ...room]);
    case OS.iOS:
      final isSimulator = code.iOS.targetSdk == IOSSdk.iPhoneSimulator;
      final triple =
          '$architecture-apple-ios${_text(code.iOS.deploymentVersion)}${isSimulator ? '-simulator' : ''}';
      final sdk = await _run('xcrun', [
        '--sdk',
        isSimulator ? 'iphonesimulator' : 'iphoneos',
        '--show-sdk-path',
      ]);
      return _Target(
        triple,
        arguments: ['--triple', triple, '--sdk', sdk.trim(), ...room],
      );
    case OS.linux:
      _checkHost(code);
      return _Target('$architecture-unknown-linux-gnu', arguments: static);
    case OS.windows:
      _checkHost(code);
      return _Target(
        '$architecture-unknown-windows-msvc',
        arguments: ['--static-swift-stdlib'],
        environment: _windowsEnvironment(input, code),
      );
    case OS.android:
      final sdk = _define(input, 'swift_android_sdk');
      if (sdk == null) {
        throw BuildError(
          message:
              'Set the user define "swift_android_sdk" of ${input.packageName} in pubspec.yaml. '
              'See "swift sdk list".',
        );
      }
      final compiler = _ndkCompiler(code);
      final triple =
          '$architecture-unknown-linux-android${code.android.targetNdkApi}';
      return _Target(
        triple,
        arguments: [
          '--swift-sdk',
          sdk,
          '--triple',
          triple,
          ...static,
          // Android 15 devices can have memory pages of 16 KB.
          '-Xlinker',
          '-z',
          '-Xlinker',
          'max-page-size=16384',
        ],
        environment: {
          'ANDROID_NDK_HOME': compiler.resolve('../../../../../').toFilePath(),
        },
        // The Swift runtime needs the C++ library, which is not a part of Android.
        libraries: [
          compiler.resolve(
            '../sysroot/usr/lib/$architecture-linux-android/libc++_shared.so',
          ),
        ],
      );
    default:
      throw UnsupportedError(
        'swift-bridgegen does not support ${code.targetOS}',
      );
  }
}

String _text(AppleVersion version) => '${version.major}.${version.minor}';

void _checkHost(CodeConfig code) {
  if (code.targetOS == OS.current &&
      code.targetArchitecture == Architecture.current) {
    return;
  }
  throw UnsupportedError(
    'Swift for ${code.targetOS} ${code.targetArchitecture} must be built on such a computer',
  );
}

/// Hooks get only a few environment variables. Swift for Windows needs the linker of Visual Studio, the path of its
/// SDK, and its own DLLs. The Swift installer always uses these folders:
///
///     <Swift>\Toolchains\<version>+<kind>\usr\bin\swift.exe
///     <Swift>\Runtimes\<version>\usr\bin
///     <Swift>\Platforms\<version>\Windows.platform\Developer\SDKs\Windows.sdk
Map<String, String> _windowsEnvironment(BuildInput input, CodeConfig code) {
  final path = Platform.environment['PATH'] ?? '';
  final linker = code.cCompiler?.linker;
  if (linker == null) {
    throw BuildError(message: 'Flutter did not find Visual Studio');
  }
  final define = _define(input, 'swift');
  final swift = define != null
      ? File(define)
      : path
            .split(';')
            .where((folder) => folder.isNotEmpty)
            .map((folder) => File('$folder\\swift.exe'))
            .firstWhere(
              (file) => file.existsSync(),
              orElse: () => throw BuildError(
                message:
                    'swift.exe is not in PATH. Install Swift from swift.org.',
              ),
            );
  final toolchain = swift.absolute.parent.parent.parent;
  final version = toolchain.uri.pathSegments
      .lastWhere((segment) => segment.isNotEmpty)
      .split('+')
      .first;
  final root = toolchain.parent.parent.path;
  return {
    'SDKROOT':
        Platform.environment['SDKROOT'] ??
        '$root\\Platforms\\$version\\Windows.platform\\Developer\\SDKs\\Windows.sdk',
    'PATH': [
      swift.absolute.parent.path,
      '$root\\Runtimes\\$version\\usr\\bin',
      File.fromUri(linker).parent.path,
      path,
    ].join(';'),
  };
}

/// The compiler that Flutter gives to the hook: `<ndk>/toolchains/llvm/prebuilt/<host>/bin/clang`.
Uri _ndkCompiler(CodeConfig code) =>
    code.cCompiler?.compiler ??
    (throw BuildError(message: 'Flutter did not find an Android NDK'));

/// All files that can change the result, also those of local package dependencies.
Future<List<Uri>> _sources(
  String swift,
  Uri package,
  Uri scratch,
  Map<String, String> environment,
) async {
  final text = await _run(swift, [
    'package',
    '--package-path',
    package.toFilePath(),
    '--scratch-path',
    scratch.toFilePath(),
    'show-dependencies',
    '--format',
    'json',
  ], environment);
  final roots = <String>{};
  void visit(Map<String, Object?> node) {
    final path = node['path']! as String;
    // Downloaded packages are fixed by Package.resolved.
    if (!path.startsWith(scratch.toFilePath())) roots.add(path);
    for (final child in node['dependencies']! as List<Object?>) {
      visit(child! as Map<String, Object?>);
    }
  }

  visit(jsonDecode(text.substring(text.indexOf('{'))) as Map<String, Object?>);

  final files = <Uri>[];
  for (final root in roots) {
    for (final name in ['Package.swift', 'Package.resolved']) {
      final file = File('$root/$name');
      if (file.existsSync()) files.add(file.absolute.uri);
    }
    final sources = Directory('$root/Sources');
    if (!sources.existsSync()) continue;
    files.add(sources.absolute.uri);
    for (final entity in sources.listSync(recursive: true)) {
      files.add(entity.absolute.uri);
    }
  }
  return files;
}

Future<String> _run(
  String command,
  List<String> arguments, [
  Map<String, String> environment = const {},
]) async {
  final result = await Process.run(
    command,
    arguments,
    environment: environment,
  );
  if (result.exitCode != 0) {
    throw BuildError(
      message:
          '$command ${arguments.join(' ')}\nfailed with exit code ${result.exitCode}\n'
          '${result.stdout}\n${result.stderr}',
    );
  }
  return result.stdout as String;
}
