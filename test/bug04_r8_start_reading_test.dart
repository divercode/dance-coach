// BUG-04 第三轮（产品经理的复现，收进来做回归）：刚开播手机最忙，第一次查到"动了"的那个读数可能是旧的，或者来回很慢——
// 开播时刻估错 0.1 秒以上时，好录像不能被当成"往前跳""中途停过"。
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_media.dart';

const _a = Duration(seconds: 10);

/// 返回合成参数、页面上怎么说的、录像里原视频经过 A 点的真实时刻（毫秒，从录像第 0 帧算）。
Future<(Map<Object?, Object?>?, String, int?)> _take(
  WidgetTester tester,
  double speed,
  void Function(FakeVideo v) setup,
) async {
  final f = installFakes(tester);
  setup(f.video);
  await tester.pumpWidget(
    MaterialApp(
      home: RecordPage(
        videoPath: 'source.mp4',
        a: _a,
        b: const Duration(seconds: 16),
        speed: speed,
        mirrored: false,
        config: const PracticeConfig(
          countdownSeconds: 3,
          countdownSound: false,
        ),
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
  for (var i = 0; i < 6000; i++) {
    if (f.native.exports.isNotEmpty ||
        find.textContaining('作废').evaluate().isNotEmpty) {
      break;
    }
    await tester.pump(const Duration(milliseconds: 4));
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
  for (final speed in [0.5, 1.0, 1.5]) {
    for (final lag in [60, 110, 150, 200]) {
      testWidgets('R8 $speed× 开播头 0.25 秒报的是 ${lag}ms 前的位置：照常录到 B 点、对准', (
        tester,
      ) async {
        final (e, said, truth) = await _take(tester, speed, (v) {
          v.startLag = Duration(milliseconds: lag);
          v.startLagFor = const Duration(milliseconds: 250);
        });
        // ignore: avoid_print
        print(
          'R8 $speed×/旧 $lag：录到 ${e?['sourceEndMs']}，$said，录像从 ${e?['recordingStartMs']} 开始',
        );
        expect(e?['sourceEndMs'] as int? ?? 0, greaterThan(15800));
        expect(
          ((e?['recordingStartMs'] as int? ?? -9999) - truth!).abs(),
          lessThanOrEqualTo(33),
        );
        await tester.pumpWidget(const SizedBox());
      });
    }
    for (final late in [false, true]) {
      for (final slow in [120, 250, 400]) {
        testWidgets(
          'R8b $speed× 查到开播的那一次要 ${slow}ms 才回来（${late ? '回来前' : '一发出'}取的位置）：照常录到 B 点、对准',
          (tester) async {
            final (e, said, truth) = await _take(tester, speed, (v) {
              v.slowAt = Duration(microseconds: (15100 / speed).round());
              v.slowFor = Duration(milliseconds: slow);
              v.slowLate = late;
            });
            // ignore: avoid_print
            print(
              'R8b $speed×/慢 $slow ${late ? '后取' : '先取'}：录到 ${e?['sourceEndMs']}，$said，录像从 ${e?['recordingStartMs']} 开始',
            );
            expect(e?['sourceEndMs'] as int? ?? 0, greaterThan(15800));
            expect(
              ((e?['recordingStartMs'] as int? ?? -9999) - truth!).abs(),
              lessThanOrEqualTo(33),
            );
            await tester.pumpWidget(const SizedBox());
          },
        );
      }
    }
  }
  // 头 1 秒里真停，还是要查得出来。
  for (final at in [200, 500, 900, 1500]) {
    testWidgets('R8c 开播 ${at}ms 后真停 300ms：不能当成开播估错', (tester) async {
      final (e, said, truth) = await _take(tester, 1, (v) {
        v.stallAt = _a + Duration(milliseconds: at);
        v.stallFor = const Duration(milliseconds: 300);
      });
      // ignore: avoid_print
      print(
        'R8c 停在 $at：录到 ${e?['sourceEndMs']}，$said，录像从 ${e?['recordingStartMs']} 开始',
      );
      expect(said, at < 1000 ? '作废' : '说中途停过');
      await tester.pumpWidget(const SizedBox());
    });
  }
}
