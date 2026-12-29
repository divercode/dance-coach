// BUG-04 第三轮（产品经理的复现，收进来做回归）：播放器忙的时候，报的位置有一小会儿是老的，过后一下补齐——声音没停过，不能当成"中途停过"。
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_media.dart';

const _a = Duration(seconds: 10);

/// 返回合成参数、页面上怎么说的、录像里原视频经过 A 点的真实时刻（毫秒，从录像第 0 帧算）。
Future<(Map<Object?, Object?>?, String, int?)> _take(
  WidgetTester tester,
  void Function(FakeVideo v) setup,
) async {
  final f = installFakes(tester);
  setup(f.video);
  await tester.pumpWidget(
    const MaterialApp(
      home: RecordPage(
        videoPath: 'source.mp4',
        a: _a,
        b: Duration(seconds: 16),
        speed: 1,
        mirrored: false,
        config: PracticeConfig(countdownSeconds: 3, countdownSound: false),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  // 录制页的原视频（对比页会再开一个，要在那之前拿到）。
  final src = f.video.source!;
  await tester.tap(find.text('开始'));
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(seconds: 1));
  }
  for (var i = 0; i < 2000; i++) {
    if (f.native.exports.isNotEmpty ||
        find.textContaining('作废').evaluate().isNotEmpty) {
      break;
    }
    await tester.pump(const Duration(milliseconds: 20));
  }
  final voided = find.textContaining('作废').evaluate().isNotEmpty;
  await tester.pump(const Duration(milliseconds: 300));
  final said = find.textContaining('只保留了前面这一段').evaluate().isNotEmpty;
  // OPT-10：先录上再数拍，录像开头多出数拍的几秒，不再是固定的 87～153ms；和真实的比
  // （起播点就是 A，原视频真正走起来的时刻就是经过 A 点的时刻）。
  final started = src.startedAt;
  final frame0 = f.camera.frame0;
  return (
    f.native.exports.isEmpty ? null : f.native.exports.first,
    voided ? '作废' : (said ? '说中途停过' : '没提示'),
    started == null || frame0 == null
        ? null
        : started.difference(frame0).inMilliseconds,
  );
}

void main() {
  for (final from in [60, 300, 1500]) {
    for (final len in [100, 150, 200, 250, 300, 400]) {
      testWidgets('R7 开播 ${from}ms 后位置 ${len}ms 没更新、过后补齐：照常录到 B 点', (
        tester,
      ) async {
        final (e, said, truth) = await _take(tester, (v) {
          v.staleFrom = Duration(milliseconds: from);
          v.staleFor = Duration(milliseconds: len);
        });
        // ignore: avoid_print
        print(
          'R7 $from/$len：录到 ${e?['sourceEndMs']}，$said，录像从 ${e?['recordingStartMs']} 开始',
        );
        expect(e?['sourceEndMs'] as int? ?? 0, greaterThan(15800));
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
  for (final len in [150, 300, 1000]) {
    testWidgets('R7b 真停 ${len}ms：还是要查出来，截在停住的地方', (tester) async {
      final (e, said, truth) = await _take(tester, (v) {
        v.stallAt = _a + const Duration(seconds: 3);
        v.stallFor = Duration(milliseconds: len);
      });
      // ignore: avoid_print
      print(
        'R7b 停 $len：录到 ${e?['sourceEndMs']}，$said，录像从 ${e?['recordingStartMs']} 开始',
      );
      expect(e?['sourceEndMs'] as int? ?? 0, inInclusiveRange(12900, 13100));
      // 真停时基准不跟着走，对齐不被带偏（没有停顿时录像从 120 开始）。
      expect(
        ((e?['recordingStartMs'] as int? ?? -9999) - truth!).abs(),
        lessThanOrEqualTo(10),
      );
      await tester.pumpWidget(const SizedBox());
    });
  }
}
