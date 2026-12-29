// BUG-12 2.2：合成一开始就抛出 Error（旧手机上 NoClassDefFoundError: LogSessionId）也不能闪退。
// 安卓端接住以后当成合成失败从平台通道报回来：页面写合成出错、录像还在，能存录像，"重试"能
// 重新合成；原因写进测试记录。
import 'dart:io';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/compare/compare_page.dart';
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/test_log.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_media.dart';

Duration ms(num v) => Duration(microseconds: (v * 1000).round());

Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 6000 && !done(); i++) {
    await tester.pump(ms(10));
  }
  expect(done(), isTrue, reason: '60 秒还没到');
}

bool shows(String t) => find.textContaining(t).evaluate().isNotEmpty;

void main() {
  testWidgets('合成一开始就出错：失败页写合成出错、录像还在、记进测试记录；存录像能存；重试能合成', (tester) async {
    final f = installFakes(tester);
    resetRecordStartLatency(
      StartLatencyModel()
        ..record(AudioOutput.speaker, StartKind.resume, 120)
        ..record(AudioOutput.speaker, StartKind.resume, 120),
    );
    TestLog.reset();
    f.native.exportError =
        'START_FAILED: NoClassDefFoundError: Failed resolution of: '
        'Landroid/media/metrics/LogSessionId;';
    await tester.pumpWidget(
      const MaterialApp(
        home: RecordPage(
          videoPath: 'source.mp4',
          a: Duration(seconds: 10),
          b: Duration(seconds: 14),
          speed: 1,
          mirrored: false,
          config: PracticeConfig(
            countdownType: CountdownType.beats,
            countdownBeats: 4,
          ),
          bpm: 120,
          grid: BeatGrid(bpm: 120),
        ),
      ),
    );
    await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
    await tester.tap(find.text('开始'));
    await pumpUntil(tester, () => shows('这台手机合成时出错了'));
    expect(shows('NoClassDefFoundError'), isFalse, reason: '英文不写在页面上');
    final cmp = tester.widget<ComparePage>(find.byType(ComparePage));
    expect(File(cmp.recordingPath).existsSync(), isTrue, reason: '录像还在');
    expect(
      TestLog.instance.recent(TestLog.error, 5).join(),
      contains('LogSessionId'),
    );
    await tester.tap(find.text('保存我的录像'));
    await pumpUntil(tester, () => f.native.saved.isNotEmpty);
    expect(f.native.saved.last, cmp.recordingPath);
    await pumpUntil(tester, () => !shows('录像已保存'));
    f.native.exportError = null;
    final before = f.native.exports.length;
    await tester.tap(find.text('重试'));
    await pumpUntil(tester, () => f.native.exports.length > before);
    await pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 12));
  });
}
