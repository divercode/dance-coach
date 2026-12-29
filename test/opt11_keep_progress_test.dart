// OPT-11 第一批：停一下进度还在（2.1）、倒计时休息中也能改（2.2）、拖过终点不算练完一遍（2.5）。
// 引擎这一层的用例；页面那一层的见 opt11_keep_progress_screen_test.dart。
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'feat03_eights_test.dart' show Harness, ms, sec;

/// A = 4 秒、B = 8 秒，点播放（循环练习）。
Future<Harness> looping(PracticeConfig config) async {
  final h = Harness(config: config);
  h.engine
    ..setA(sec(4))
    ..setB(sec(8));
  await h.engine.togglePlay();
  // 等到真的在放（可能先倒计时），再放 1 秒：在第 1 遍中间。
  for (var i = 0; i < 1000 && h.engine.phase != PracticePhase.playing; i++) {
    await h.run(ms(10));
  }
  await h.run(sec(1));
  return h;
}

void near(Harness h, num at, {int within = 80}) => expect(
  (h.player.pos - sec(at)).inMilliseconds.abs(),
  lessThanOrEqualTo(within),
  reason: '视频在 ${h.player.pos}，应该在 $at 秒附近',
);

void main() {
  group('2.5 / UT-16 拖过终点不算练完一遍', () {
    for (final (name, config) in [
      (
        '不倒计时、不休息',
        const PracticeConfig(countdownType: CountdownType.off, repeatCount: 5),
      ),
      (
        '每一遍倒计时',
        const PracticeConfig(
          countdownType: CountdownType.seconds,
          countdownSeconds: 3,
          repeatCount: 5,
        ),
      ),
      (
        '休息 5 秒',
        const PracticeConfig(
          countdownType: CountdownType.off,
          restSeconds: 5,
          repeatCount: 5,
        ),
      ),
    ]) {
      test('$name：播放中拖到 B 以后 5 次（一次拖到最末尾），还是这一遍、接着放', () async {
        final h = await looping(config);
        expect(h.engine.phase, PracticePhase.playing);
        final loop = h.engine.loopIndex;
        for (final target in [9, 10, 30, 119.9, 120]) {
          // 一次拖动是好几下 seek。
          for (var i = 0; i < 5; i++) {
            await h.engine.seek(sec(target) + ms(i * 50));
          }
          await h.run(ms(300));
          expect(h.engine.phase, PracticePhase.playing, reason: '拖到 $target');
          expect(h.engine.loopIndex, loop, reason: '拖到 $target');
          expect(h.player.playing, isTrue, reason: '没有停住不走');
          near(h, 4.3);
        }
        expect(h.notices, isNot(contains(kPracticeDoneText)));
      });
    }

    test('正在练最后一遍拖过 B：不会因此练完', () async {
      final h = await looping(
        const PracticeConfig(countdownType: CountdownType.off, repeatCount: 1),
      );
      await h.engine.seek(sec(30));
      await h.run(ms(300));
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.notices, isNot(contains(kPracticeDoneText)));
      near(h, 4.3);
    });

    test('拖到 B 以前的：从那里接着放，放到 B 照常算一遍', () async {
      final h = await looping(
        const PracticeConfig(countdownType: CountdownType.off, repeatCount: 5),
      );
      final loop = h.engine.loopIndex;
      await h.engine.seek(sec(7));
      await h.run(ms(1200));
      expect(h.engine.loopIndex, loop + 1);
    });

    test('头半遍（边放边设好 A、B）拖过 B：回到 A 接着放，从这时起算第 1 遍', () async {
      final h = Harness(
        config: const PracticeConfig(countdownType: CountdownType.seconds),
      );
      await h.engine.togglePlay();
      await h.run(sec(5));
      h.engine
        ..setA(sec(4))
        ..setB(sec(8));
      await h.run(ms(100));
      expect(h.engine.loopIndex, 0);
      await h.engine.seek(sec(20));
      await h.run(ms(300));
      expect(h.engine.phase, PracticePhase.playing, reason: '不倒计时');
      expect(h.engine.loopIndex, 1);
      near(h, 4.3);
    });

    test('没在循环练习：拖到哪里就从哪里放', () async {
      final h = Harness(
        config: const PracticeConfig(countdownType: CountdownType.off),
      );
      await h.engine.togglePlay();
      await h.run(sec(2));
      await h.engine.seek(sec(30));
      await h.run(ms(300));
      near(h, 30.3);
    });
  });
}
