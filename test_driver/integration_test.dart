// integration_test 的驱动：把性能测试的结果写到 build/perf/（OPT-06 TC-09，用法见 README）。
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver(
  responseDataCallback: (data) async {
    if (data == null) return;
    final dir = Directory('build/perf')..createSync(recursive: true);
    final stamp = DateTime.now()
        .toIso8601String()
        .split('.')
        .first
        .replaceAll(':', '');
    final name = '${dir.path}/${(data['test'] ?? 'perf').toString().toLowerCase()}-$stamp';
    File('$name.json').writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(data),
    );
    File('$name.md').writeAsStringSync('${data['summary'] ?? ''}');
    print('结果已写到 $name.json 和 $name.md');
    print(data['summary']);
  },
);
