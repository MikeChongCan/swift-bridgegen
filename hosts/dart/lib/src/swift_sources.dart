import 'dart:convert';
import 'dart:io';

/// Runs `swift` with these arguments and returns its output.
typedef RunSwift = Future<String> Function(List<String> arguments);

/// All files that can change the build of the Swift package at [package], also those of local packages that it uses.
///
/// A target can have any folder, so SwiftPM must say which ones they are. [scratch] is the build folder.
Future<List<Uri>> swiftSources(Uri package, Uri scratch, RunSwift run) async {
  Future<Map<String, Object?>> ask(String path, List<String> command) async {
    final text = await run([
      'package',
      '--package-path',
      path,
      '--scratch-path',
      scratch.toFilePath(),
      ...command,
    ]);
    return jsonDecode(text.substring(text.indexOf('{')))
        as Map<String, Object?>;
  }

  final roots = <String>{};
  void visit(Map<String, Object?> node) {
    final path = node['path']! as String;
    // Downloaded packages are fixed by Package.resolved.
    if (!path.startsWith(scratch.toFilePath())) roots.add(path);
    for (final child in node['dependencies']! as List<Object?>) {
      visit(child! as Map<String, Object?>);
    }
  }

  visit(
    await ask(package.toFilePath(), ['show-dependencies', '--format', 'json']),
  );

  final files = <Uri>{};
  void add(Directory folder) {
    // The hook also runs again when a folder changes, for example for a new file.
    files.add(folder.absolute.uri);
    for (final entity in folder.listSync()) {
      final name = entity.uri.pathSegments.lastWhere((part) => part.isNotEmpty);
      // For example `.build` in a target with the path ".".
      if (name.startsWith('.')) continue;
      entity is Directory ? add(entity) : files.add(entity.absolute.uri);
    }
  }

  for (final root in roots) {
    for (final name in ['Package.swift', 'Package.resolved']) {
      final file = File('$root/$name');
      if (file.existsSync()) files.add(file.absolute.uri);
    }
    final description = await ask(root, ['describe', '--type', 'json']);
    for (final target in description['targets']! as List<Object?>) {
      final {'path': String path, 'type': String type} = target! as Map;
      if (type == 'test') continue;
      final folder = Directory('$root/$path');
      if (folder.existsSync()) add(folder);
    }
  }
  return files.toList();
}
