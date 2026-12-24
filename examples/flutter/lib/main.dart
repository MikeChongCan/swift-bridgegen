import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'src/checks.dart';

void main() => runApp(const DemoApp());

class DemoApp extends StatelessWidget {
  const DemoApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'swift-bridgegen',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(colorSchemeSeed: Colors.deepOrange),
    home: const ChecksPage(),
  );
}

/// Runs all checks at the start and shows one line for each feature.
class ChecksPage extends StatefulWidget {
  const ChecksPage({super.key});

  @override
  State<ChecksPage> createState() => _ChecksPageState();
}

class _ChecksPageState extends State<ChecksPage> {
  /// No entry: not finished. Null: passed. Text: the error.
  final Map<String, String?> _results = {};
  bool _isRunning = false;

  @override
  void initState() {
    super.initState();
    _runAll();
  }

  Future<void> _runAll() async {
    setState(() {
      _isRunning = true;
      _results.clear();
    });
    for (final check in checks) {
      String? problem;
      try {
        await check.run().timeout(const Duration(seconds: 30));
      } catch (error) {
        problem = '$error';
      }
      // `print` goes to the console on every platform, also in release mode.
      debugPrint(
        'BRIDGE ${problem == null ? 'PASS' : 'FAIL'} ${check.name}${problem == null ? '' : ': $problem'}',
      );
      if (!mounted) return;
      setState(() => _results[check.name] = problem);
    }
    debugPrint('BRIDGE DONE $_passed/${checks.length} passed');
    setState(() => _isRunning = false);
  }

  int get _passed => _results.values.where((problem) => problem == null).length;

  @override
  Widget build(BuildContext context) {
    final failed = _results.length - _passed;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          '$_passed/${checks.length} passed${failed > 0 ? ', $failed FAILED' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: _isRunning ? null : _runAll,
            child: const Text('Run again'),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(24),
          child: Text(
            'Swift in Flutter on ${Platform.operatingSystem}, ${kReleaseMode ? 'release' : 'debug'}',
          ),
        ),
      ),
      body: GridView.extent(
        maxCrossAxisExtent: 320,
        childAspectRatio: 8,
        padding: const EdgeInsets.all(8),
        children: [for (final check in checks) _row(check.name)],
      ),
    );
  }

  Widget _row(String name) {
    final problem = _results[name];
    final (icon, color) = switch (_results.containsKey(name)) {
      false => (Icons.hourglass_empty, Colors.grey),
      true when problem == null => (Icons.check_circle, Colors.green),
      true => (Icons.error, Colors.red),
    };
    return Row(
      children: [
        Icon(icon, color: color, size: 18),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            problem == null ? name : '$name: $problem',
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}
