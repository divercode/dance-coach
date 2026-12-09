import 'package:dance_coach/compare/compare_math.dart';
import 'package:flutter_test/flutter_test.dart';

Duration ms(int v) => Duration(milliseconds: v);

void main() {
  group('对比时间换算', () {
    const base = CompareTiming(
      sourceStart: Duration(seconds: 10),
      sourceEnd: Duration(seconds: 20),
      speed: 0.5,
      recordingDuration: Duration(seconds: 25),
      lead: Duration(milliseconds: 300),
    );

    test('慢放时原视频按速度走，录像按真实时间走', () {
      expect(base.srcAt(Duration.zero), const Duration(seconds: 10));
      expect(base.srcAt(const Duration(seconds: 4)), const Duration(seconds: 12));
      expect(base.recAt(Duration.zero), ms(300));
      expect(base.recAt(const Duration(seconds: 4)), ms(4300));
    });

    test('长度取两边都有画面的部分', () {
      // 原视频 10 秒 ÷ 0.5 = 20 秒；录像去掉开头 0.3 秒还有 24.7 秒。
      expect(base.length, const Duration(seconds: 20));
      final shortRec = CompareTiming(
        sourceStart: base.sourceStart,
        sourceEnd: base.sourceEnd,
        speed: base.speed,
        recordingDuration: const Duration(seconds: 8),
        lead: ms(300),
      );
      expect(shortRec.length, ms(7700));
    });

    test('微调成负数时原视频从稍后开始', () {
      final t = base.withLead(ms(-400));
      expect(t.recordingStart, Duration.zero);
      // 录像晚了 0.4 秒真实时间 = 原视频 0.2 秒。
      expect(t.sourceFrom, ms(10200));
      expect(t.srcAt(Duration.zero), ms(10200));
      expect(t.length, ms(19600));
    });

    test('录像比提前量还短时长度为 0', () {
      final t = base.withLead(const Duration(seconds: 30));
      expect(t.length, Duration.zero);
    });
  });

  group('合成尺寸', () {
    test('横版原视频 + 竖版录像', () {
      final (w, top, bottom) = stackLayout(16 / 9, 9 / 16);
      expect(w, 720);
      expect(top, 406); // 405 取偶数
      expect(bottom, 1280);
    });

    test('都是竖版时总高超过 1920 会整体缩小', () {
      final (w, top, bottom) = stackLayout(9 / 16, 9 / 16);
      expect(top + bottom, lessThanOrEqualTo(1922));
      expect(w, 540);
      expect(w.isEven && top.isEven && bottom.isEven, isTrue);
    });

    test('比例未知时用默认值', () {
      expect(stackLayout(0, 0), stackLayout(16 / 9, 9 / 16));
    });
  });

  group('回放同步校正（BUG-01）', () {
    test('UT-01 没有偏差时正常速度', () {
      expect(recordingCorrection(Duration.zero), const SyncSetRate(1.0));
    });

    test('UT-02 死区边界 ±40ms 仍算对齐', () {
      expect(recordingCorrection(ms(40)), const SyncSetRate(1.0));
      expect(recordingCorrection(ms(-40)), const SyncSetRate(1.0));
    });

    test('UT-03 录像超前 100ms 放慢到 0.95', () {
      expect(recordingCorrection(ms(100)), const SyncSetRate(0.95));
    });

    test('UT-04 录像落后 100ms 加快到 1.05', () {
      expect(recordingCorrection(ms(-100)), const SyncSetRate(1.05));
    });

    test('UT-05 ±300ms 调速被限制在 0.90 / 1.10', () {
      expect(recordingCorrection(ms(300)), const SyncSetRate(0.9));
      expect(recordingCorrection(ms(-300)), const SyncSetRate(1.1));
    });

    test('UT-06 ±500ms 是跳转边界，仍然调速', () {
      expect(recordingCorrection(ms(500)), const SyncSetRate(0.9));
      expect(recordingCorrection(ms(-500)), const SyncSetRate(1.1));
    });

    test('UT-07 超过 500ms 跳转', () {
      expect(recordingCorrection(ms(501)), const SyncSeek());
      expect(recordingCorrection(ms(-800)), const SyncSeek());
    });

    test('进度按原视频位置换算，和 srcAt 互逆', () {
      const timing = CompareTiming(
        sourceStart: Duration(seconds: 10),
        sourceEnd: Duration(seconds: 20),
        speed: 0.5,
        recordingDuration: Duration(seconds: 25),
        lead: Duration(milliseconds: 300),
      );
      expect(timing.tAtSource(const Duration(seconds: 12)),
          const Duration(seconds: 4));
      for (final t in [0, 1234, 9999]) {
        expect(timing.tAtSource(timing.srcAt(ms(t))), ms(t));
      }
    });
  });
}
