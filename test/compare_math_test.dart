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
}
