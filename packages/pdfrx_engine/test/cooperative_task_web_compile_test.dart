@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('the cooperative task interface compiles for the Web', () async {
    final output = await Directory('.dart_tool').createTemp('pdfrx_web_compile_');
    addTearDown(() => output.delete(recursive: true));
    final result = await Process.run(Platform.resolvedExecutable, [
      'compile',
      'js',
      '-o',
      '${output.path}/main.js',
      'test/web/cooperative_task_interface_web.dart',
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('the cooperative task interface imports no native-only library', () {
    final source = File('lib/src/pdfrx_cooperative_task.dart').readAsStringSync();
    final imports = RegExp(r"^(?:import|export) '([^']+)'", multiLine: true).allMatches(source).map((m) => m[1]!);
    expect(imports, isNotEmpty);
    for (final uri in imports) {
      expect(uri, isNot(anyOf(startsWith('dart:isolate'), startsWith('dart:ffi'), contains('pdfium_dart'))));
      expect(uri, isNot(contains('native/')));
    }
  });
}
