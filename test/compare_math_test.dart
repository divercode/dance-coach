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

  group('合成画幅（OPT-01）', () {
    test('UT-01 横版原视频 + 竖版录像', () {
      final l = stackLayout(16 / 9, 9 / 16);
      expect((l.width, l.height), (1080, 1920));
      expect(l.half, 958);
      expect(l.top, const PixelRect(0, 174, 1080, 608));
      expect(l.bottom.width, 538);
      expect(l.bottom.height, 958);
      expect(l.bottom.y, 962);
      expect(l.bottom.x, 270);
    });

    test('UT-02 两路都是竖版', () {
      final l = stackLayout(9 / 16, 9 / 16);
      expect((l.top.width, l.top.height), (538, 958));
      expect((l.bottom.width, l.bottom.height), (538, 958));
      expect(l.top.x, l.bottom.x);
      expect(l.top.x, 270);
    });

    test('UT-03 4:3 原视频', () {
      final l = stackLayout(4 / 3, 9 / 16);
      expect((l.top.width, l.top.height), (1080, 810));
      expect(l.top.y, 74);
    });

    test('UT-04 编码器不支持 1080×1920 时 720×1280', () {
      final l = stackLayout(16 / 9, 9 / 16, fullHd: false);
      expect((l.width, l.height), (720, 1280));
      expect(l.half, 638);
      expect((l.top.width, l.top.height), (720, 406));
      expect(l.bottom.height, 638);
    });

    test('UT-05 比例无效时用默认值', () {
      for (final bad in [0.0, -1.0, double.nan, double.infinity]) {
        final l = stackLayout(bad, bad);
        final d = stackLayout(16 / 9, 9 / 16);
        expect(l.top, d.top);
        expect(l.bottom, d.bottom);
      }
    });

    test('UT-06 都是偶数，不超出自己的区域', () {
      for (final full in [true, false]) {
        for (final s in [0.3, 9 / 16, 1.0, 4 / 3, 16 / 9, 2.39, 5.0]) {
          for (final r in [0.3, 9 / 16, 3 / 4, 1.0, 16 / 9]) {
            final l = stackLayout(s, r, fullHd: full);
            expect(l.half * 2 + l.divider, l.height);
            for (final (rect, area) in [
              (l.top, l.topArea),
              (l.bottom, l.bottomArea),
            ]) {
              for (final v in [rect.x, rect.y, rect.width, rect.height]) {
                expect(v.isEven, isTrue, reason: '$s $r $rect');
              }
              expect(rect.x, greaterThanOrEqualTo(area.x));
              expect(rect.y, greaterThanOrEqualTo(area.y));
              expect(rect.right, lessThanOrEqualTo(area.right));
              expect(rect.bottom, lessThanOrEqualTo(area.bottom));
              // 至少有一边占满（完整放进、尽量大）。
              expect(
                rect.width == area.width || rect.height == area.height,
                isTrue,
                reason: '$s $r $rect',
              );
            }
          }
        }
      }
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
