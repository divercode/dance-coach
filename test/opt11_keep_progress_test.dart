// OPT-11 第一批：停一下进度还在（2.1）、倒计时休息中也能改（2.2）、拖过终点不算练完一遍（2.5）。
// 引擎这一层的用例；页面那一层的见 opt11_keep_progress_screen_test.dart。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/pending_detect.dart';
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

  // ------------------------------------------------------------ 2.1

  test('2.1 第 5 条：播放中重新设了点、遍数记成 0，挂着的识别结果还挂着，回到起点（第 1 遍）才用', () {
    final slot = PendingDetectSlot()
      ..hold(
        const PendingDetect(
          videoKey: 'v',
          outcome: 'high',
          grid: BeatGrid(bpm: 120),
          oneUnsure: false,
          manual: false,
          loop: 7,
        ),
      );
    expect(slot.take(videoKey: 'v', practicing: true, loop: 0), isNull);
    expect(slot.isEmpty, isFalse);
    expect(slot.take(videoKey: 'v', practicing: true, loop: 1), isNotNull);
  });

  group('2.1 停一下，进度还在', () {
    // 渐进加速每 2 遍加 0.1：第 7 遍是 0.9×。
    const c7 = PracticeConfig(
      countdownType: CountdownType.seconds,
      countdownSeconds: 3,
      countdownTrigger: CountdownTrigger.firstLoopOnly,
      trainerEnabled: true,
    );

    test('UT-01 ① 播放中暂停：从停着的地方接着放，不倒计时', () async {
      final h = await atLoop(c7, 7);
      await h.engine.togglePlay();
      await playHere(h, loop: 7);
      expect(h.engine.currentSpeed, closeTo(0.9, 1e-9));
    });

    test('UT-01 ① 暂停以后拖、逐帧、退、进：从停着的地方接着放', () async {
      final h = await atLoop(c7, 7);
      await h.engine.togglePlay();
      await h.engine.seek(h.player.pos - sec(2));
      await h.engine.stepFrame(1);
      await h.engine.moveTo(h.player.pos - sec(1));
      await h.engine.moveTo(h.player.pos + sec(1));
      await playHere(h, loop: 7);
    });

    for (final (name, stopIt) in <(String, Future<void> Function(Harness))>[
      ('播放中切走（stop）', (h) => h.engine.stop()),
      (
        '暂停着去录制页（先暂停、再 stop）',
        (h) async {
          await h.engine.togglePlay();
          await h.engine.stop();
        },
      ),
    ]) {
      test('UT-01 ③ $name：从这一遍的起点先倒计时，第 7 遍 0.9×', () async {
        final h = await atLoop(c7, 7);
        await stopIt(h);
        expect(h.engine.phase, PracticePhase.idle);
        expect(h.engine.loopIndex, 7, reason: '点播放之前页面上写的也是第 7 遍');
        expect(h.engine.resumesProgress, isTrue);
        await playFromStart(h, 7, speed: 0.9);
      });
    }

    for (final (name, stopIt) in <(String, Future<void> Function(Harness))>[
      ('点主按钮', (h) => h.engine.togglePlay()),
      ('拖进度条', (h) => h.engine.seek(sec(30))),
    ]) {
      test('UT-01 ③ 倒计时里$name：从这一遍的起点先倒计时，第 7 遍', () async {
        final h = await atLoop(
          c7.copyWith(countdownTrigger: CountdownTrigger.everyLoop),
          7,
        );
        await untilPhase(h, PracticePhase.countdown);
        expect(h.engine.loopIndex, 8);
        await stopIt(h);
        expect(h.engine.phase, PracticePhase.idle);
        await playFromStart(h, 8);
      });

      test('UT-01 ③ 休息时$name：从这一遍的起点先倒计时', () async {
        final h = await atLoop(c7.copyWith(restSeconds: 3), 7);
        await untilPhase(h, PracticePhase.resting);
        expect(h.engine.loopIndex, 8);
        await stopIt(h);
        expect(h.engine.phase, PracticePhase.idle);
        await playFromStart(h, 8);
      });
    }

    for (final (name, trigger, countdown) in [
      ('只在第 1 遍', CountdownTrigger.firstLoopOnly, true),
      ('每一遍', CountdownTrigger.everyLoop, true),
      ('关', CountdownTrigger.everyLoop, false),
    ]) {
      test('UT-03 倒计时"$name"：第 7 遍切走再播，第 7 遍 0.9×', () async {
        final h = await atLoop(
          c7.copyWith(
            countdownTrigger: trigger,
            countdownType: countdown
                ? CountdownType.seconds
                : CountdownType.off,
          ),
          7,
        );
        await h.engine.stop();
        await playFromStart(h, 7, countdown: countdown, speed: 0.9);
      });
    }

    group('UT-04 从第 1 遍算的', () {
      final resets = <(String, void Function(Harness))>[
        ('⟲', (h) => h.engine.restart()),
        ('换了一段', (h) => h.engine.setRange(sec(12), sec(20))),
        (
          '清除 A、B 再重新设',
          (h) {
            h.engine
              ..clearAB()
              ..setA(sec(4))
              ..setB(sec(8));
          },
        ),
        ('重新设 A（离原来 8 拍）', (h) => h.engine.setA(sec(0))),
        ('重新设 B（离原来 8 拍）', (h) => h.engine.setB(sec(12))),
        (
          '改分解方式',
          (h) {
            h.engine.updateConfig(
              h.engine.config.copyWith(drillMode: DrillMode.each),
            );
          },
        ),
      ];
      for (final paused in [false, true]) {
        for (final (name, act) in resets) {
          test('${paused ? '暂停着' : '停着'}：$name', () async {
            final h = await atLoop(c7, 7, grid: true);
            if (paused) {
              await h.engine.togglePlay();
            } else {
              await h.engine.stop();
            }
            act(h);
            await h.run(ms(10));
            if (name != '⟲') {
              expect(h.engine.loopIndex, 0, reason: '点播放之前不写第几遍');
              await playFromStart(h, 1, speed: 0.6);
            } else {
              expect(h.engine.loopIndex, 1);
            }
          });
        }
      }

      test('四拍一组的网格，重新设 A 正好离 4 拍：从第 1 遍算', () async {
        final h = await atLoop(c7, 7, grid: true, beatsPerBar: 4);
        await h.engine.stop();
        h.engine.setA(sec(2)); // 4 拍 = 2 秒
        expect(h.engine.loopIndex, 0);
      });

      test('没有网格时重新设 A 离原来 2 秒：从第 1 遍算', () async {
        final h = await atLoop(c7, 7);
        await h.engine.stop();
        h.engine.setA(sec(2));
        expect(h.engine.loopIndex, 0);
      });

      test('固定速度停在第 12 遍，打开渐进加速：第 1 遍 0.6×', () async {
        final h = await atLoop(
          const PracticeConfig(countdownType: CountdownType.off),
          12,
          segment: 1,
        );
        await h.engine.stop();
        await h.engine.updateConfig(
          h.engine.config.copyWith(trainerEnabled: true),
        );
        expect(h.engine.loopIndex, 0);
        await playFromStart(h, 1, countdown: false, speed: 0.6);
      });
    });

    group('UT-04a 还是第 7 遍的', () {
      final keeps = <(String, Future<void> Function(Harness))>[
        ('微调 A −0.1', (h) async => h.engine.nudgeA(ms(-100))),
        ('微调 B +0.1', (h) async => h.engine.nudgeB(ms(100))),
        ('微调 A −1 拍', (h) async => h.engine.nudgeA(ms(-500))),
        ('微调 B +1 个八拍', (h) async => h.engine.nudgeB(sec(4))),
        ('微调 A −1 个八拍', (h) async => h.engine.nudgeA(sec(-4))),
        ('重新设 A（离原来 1 拍）', (h) async => h.engine.setA(ms(3500))),
        ('重新设 B（离原来 3 拍）', (h) async => h.engine.setB(ms(9500))),
        ('改速度', (h) => h.engine.setSpeed(0.75)),
        (
          '改重复次数',
          (h) {
            return h.engine.updateConfig(
              h.engine.config.copyWith(repeatCount: 20),
            );
          },
        ),
        (
          '改倒计时',
          (h) {
            return h.engine.updateConfig(
              h.engine.config.copyWith(countdownSeconds: 5),
            );
          },
        ),
        (
          '改休息',
          (h) {
            return h.engine.updateConfig(
              h.engine.config.copyWith(restSeconds: 2),
            );
          },
        ),
        (
          '关掉循环再打开',
          (h) async {
            h.engine
              ..setLoopEnabled(false)
              ..setLoopEnabled(true);
          },
        ),
        (
          '关掉循环、微调 B、再打开',
          (h) async {
            h.engine
              ..setLoopEnabled(false)
              ..nudgeB(ms(100))
              ..setLoopEnabled(true);
          },
        ),
        (
          '没开分解时节拍换了、A、B 自动对齐',
          (h) async {
            h.engine
              ..setGrid(const BeatGrid(bpm: 121))
              ..setRange(ms(3970), ms(7930), byUser: false);
          },
        ),
      ];
      for (final (name, act) in keeps) {
        test('停着：$name', () async {
          final h = await atLoop(c7, 7, grid: true);
          await h.engine.stop();
          await act(h);
          await h.run(ms(10));
          expect(h.engine.loopIndex, 7);
          await playFromStart(h, 7);
        });
      }
    });

    group('UT-02 分解练习停在第 3 步第 2 遍', () {
      const each = PracticeConfig(
        countdownType: CountdownType.off,
        repeatCount: 3,
        drillMode: DrillMode.each,
      );

      test('切走再播：第 3 步第 2 遍，从这一步的开头放', () async {
        final h = await atStep(each, 2, 2);
        await h.engine.stop();
        await playFromStart(h, 2, countdown: false, start: sec(12));
        expect(h.engine.drillStepIndex, 2);
      });

      for (final (where, phase) in [
        ('停着', PracticePhase.idle),
        ('暂停着', PracticePhase.paused),
      ]) {
        test('$where微调 A −0.1、B −0.1：还是第 3 步第 2 遍', () async {
          final h = await atStep(each, 2, 2);
          if (phase == PracticePhase.idle) {
            await h.engine.stop();
          } else {
            await h.engine.togglePlay();
          }
          final before = h.engine.drillRange!;
          h.engine
            ..nudgeA(ms(-100))
            ..nudgeB(ms(-100));
          expect((h.engine.drillStepIndex, h.engine.loopIndex), (2, 2));
          expect(
            (h.engine.drillRange!.start - before.start).inMilliseconds.abs(),
            lessThanOrEqualTo(100),
          );
          await playFromStart(h, 2, countdown: false);
          expect(h.engine.drillStepIndex, 2);
        });
      }

      test('播放中微调：画面不停，还是第 3 步第 2 遍，放完是第 3 遍', () async {
        final h = await atStep(each, 2, 2);
        h.engine.nudgeA(ms(-100));
        await h.run(ms(10));
        expect(h.engine.phase, PracticePhase.playing);
        expect((h.engine.drillStepIndex, h.engine.loopIndex), (2, 2));
        await untilLoop(h, 3);
        expect(h.engine.drillStepIndex, 2);
      });

      test('次数"无限"，练够 3 遍停下，微调 A：点播放再练 3 遍；点"下一步"直接开始下一步', () async {
        for (final next in [false, true]) {
          final h = await atStep(each.copyWith(repeatCount: 0), 2, 1);
          await untilPhase(h, PracticePhase.idle);
          expect(h.engine.waitingNextStep, isTrue);
          h.engine.nudgeA(ms(-100));
          expect(h.engine.waitingNextStep, isTrue);
          expect(h.engine.drillStepIndex, 2);
          if (next) {
            await h.engine.jumpStep(1);
            expect(h.engine.drillStepIndex, 3);
            expect(h.engine.phase, PracticePhase.playing);
            expect(h.engine.loopIndex, 1);
          } else {
            await h.engine.togglePlay();
            expect((h.engine.drillStepIndex, h.engine.loopIndex), (2, 1));
          }
        }
      });
    });

    group('UT-02b 微调以后步数会变的', () {
      const each = PracticeConfig(
        countdownType: CountdownType.off,
        repeatCount: 3,
        drillMode: DrillMode.each,
      );

      test('A 点"−1 个八拍"：第 4 步第 2 遍，练的还是原来那个八拍', () async {
        final h = await atStep(each, 2, 2);
        await h.engine.stop();
        final before = h.engine.drillRange!;
        h.engine.nudgeA(sec(-4));
        expect((h.engine.drillStepIndex, h.engine.loopIndex), (3, 2));
        expect(h.engine.drillRange!.start, before.start);
      });

      test('停在整段第 2 遍，B 点"+1 拍"：还是整段第 2 遍', () async {
        final h = await atStep(each, 4, 2);
        await h.engine.stop();
        h.engine.nudgeB(ms(500));
        final plan = h.engine.drillPlan;
        final s = plan[h.engine.drillStepIndex];
        expect((s.first, s.last), (0, h.engine.eights.length - 1));
        expect(h.engine.drillStepIndex, plan.length - 1);
        expect(h.engine.loopIndex, 2);
      });

      test('停在第 3 步，B 点两下"−1 个八拍"（那个八拍不在了）：第 1 步第 1 遍', () async {
        final h = await atStep(each, 2, 2);
        await h.engine.stop();
        h.engine.nudgeB(sec(-4));
        expect((h.engine.drillStepIndex, h.engine.loopIndex), (2, 2));
        h.engine.nudgeB(sec(-4));
        expect((h.engine.drillStepIndex, h.engine.loopIndex), (0, 0));
        await playFromStart(h, 1, countdown: false, start: sec(4));
      });

      test('累加的停在第 3 步（1～3）第 2 遍，B 点"+1 个八拍"：还是第 3 步第 2 遍', () async {
        final h = await atStep(each.copyWith(drillMode: DrillMode.build), 2, 2);
        await h.engine.stop();
        h.engine.nudgeB(sec(4));
        expect((h.engine.drillStepIndex, h.engine.loopIndex), (2, 2));
      });
    });

    group('UT-04b 分解练习里别的文档定了的', () {
      const each = PracticeConfig(
        countdownType: CountdownType.off,
        repeatCount: 3,
        drillMode: DrillMode.each,
      );

      test('停着点下一步：第 4 步第 1 遍', () async {
        final h = await atStep(each, 2, 2);
        await h.engine.stop();
        await h.engine.jumpStep(1);
        await h.engine.togglePlay();
        expect((h.engine.drillStepIndex, h.engine.loopIndex), (3, 1));
      });

      for (final paused in [false, true]) {
        test('${paused ? '暂停着' : '播放中'}节拍变了：第 1 步第 1 遍', () async {
          final h = await atStep(each, 2, 2);
          if (paused) await h.engine.togglePlay();
          h.engine.setGrid(const BeatGrid(bpm: 121));
          await h.run(ms(50));
          expect(h.engine.drillStepIndex, 0);
          await h.engine.togglePlay();
          await untilPlaying(h);
          expect((h.engine.drillStepIndex, h.engine.loopIndex), (0, 1));
        });
      }
    });

    test('UT-04c 播放中重新设 A：画面不停，下一次回到起点是第 1 遍、第一档速度，不会一遍就练完', () async {
      final h = await atLoop(
        const PracticeConfig(countdownType: CountdownType.off, repeatCount: 7),
        7,
        grid: true,
      );
      h.engine.setA(sec(0));
      await h.run(ms(20));
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.engine.loopIndex, 0, reason: '页面先不写第几遍');
      await untilLoop(h, 1);
      expect(h.engine.phase, PracticePhase.playing);
      await untilLoop(h, 2);
      expect(h.notices, isNot(contains(kPracticeDoneText)));

      final t = await atLoop(
        const PracticeConfig(countdownType: CountdownType.off, repeatCount: 7),
        7,
      );
      await t.engine.updateConfig(
        t.engine.config.copyWith(trainerEnabled: true),
      );
      expect(t.engine.phase, PracticePhase.playing);
      expect(t.engine.loopIndex, 0);
      await untilLoop(t, 1);
      expect(t.engine.currentSpeed, closeTo(0.6, 1e-9));
    });

    group('UT-04d 变成了自由播放的', () {
      test('停着打开跟拍再关掉：切走再播，从 A 点先倒计时、第 1 遍', () async {
        final h = await atLoop(c7, 7);
        await h.engine.stop();
        await h.engine.playFree();
        await h.run(sec(1));
        await h.engine.stop();
        await playFromStart(h, 1, start: sec(4));
      });

      test('跟拍中自己点暂停再播：从停着的地方接着放，不写第几遍', () async {
        final h = await atLoop(c7, 7);
        await h.engine.stop();
        await h.engine.playFree();
        await h.run(sec(1));
        await h.engine.togglePlay();
        await playHere(h, loop: 0);
      });

      test('停着关掉循环、点播放、再打开循环：放到 B 回到 A 先倒计时，第 1 遍', () async {
        final h = await atLoop(
          c7.copyWith(countdownTrigger: CountdownTrigger.firstLoopOnly),
          7,
        );
        await h.engine.stop();
        h.engine.setLoopEnabled(false);
        await h.engine.seek(sec(5));
        await h.engine.togglePlay();
        h.engine.setLoopEnabled(true);
        await h.run(ms(20));
        expect(h.engine.loopIndex, 0);
        await untilPhase(h, PracticePhase.countdown);
        expect(h.engine.loopIndex, 1);
      });
    });

    group('UT-05 练完了、练够了', () {
      const r10 = PracticeConfig(
        countdownType: CountdownType.off,
        repeatCount: 10,
      );

      test('设了练 10 遍，第 7 遍切走再播：再练 4 遍就练完；练完再播从第 1 遍', () async {
        final h = await atLoop(r10, 7);
        await h.engine.stop();
        h.loops.clear();
        await h.engine.togglePlay();
        await untilPhase(h, PracticePhase.finished);
        expect(h.loops.map((e) => e.$2), [7, 8, 9, 10]);
        await h.engine.togglePlay();
        expect(h.engine.loopIndex, 1);
      });

      for (final (name, act) in <(String, Future<void> Function(Harness))>[
        ('去一次录制页', (h) => h.engine.stop()),
        ('拖一下进度条', (h) => h.engine.seek(sec(5))),
        (
          '微调一下 A（页面跟着跳过去）',
          (h) async {
            h.engine.nudgeA(ms(-100));
            await h.engine.seek(h.engine.a!, byUser: false);
          },
        ),
      ]) {
        test('练完以后$name再播：第 1 遍', () async {
          final h = await atLoop(r10.copyWith(repeatCount: 2), 2);
          await untilPhase(h, PracticePhase.finished);
          await act(h);
          expect(h.engine.loopIndex, 0);
          await h.engine.togglePlay();
          expect(h.engine.loopIndex, 1);
        });

        test('分解练习全部练完以后$name再播：第 1 步第 1 遍', () async {
          final h = await atStep(
            const PracticeConfig(
              countdownType: CountdownType.off,
              repeatCount: 1,
              drillMode: DrillMode.each,
            ),
            4,
            1,
          );
          await untilPhase(h, PracticePhase.finished);
          await act(h);
          await h.engine.togglePlay();
          await untilPlaying(h);
          expect((h.engine.drillStepIndex, h.engine.loopIndex), (0, 1));
        });
      }

      test('分解练习等"下一步"时去一次录制页再回来播：这一步第 1 遍', () async {
        final h = await atStep(
          const PracticeConfig(
            countdownType: CountdownType.off,
            repeatCount: 0,
            drillMode: DrillMode.each,
          ),
          2,
          1,
        );
        await untilPhase(h, PracticePhase.idle);
        await h.engine.stop();
        await h.engine.togglePlay();
        expect((h.engine.drillStepIndex, h.engine.loopIndex), (2, 1));
      });

      test('"继续往后播"、放过 B 以后：切走再播从第 1 遍；自己点暂停从停着的地方接着放', () async {
        for (final stop in [true, false]) {
          final h = await atLoop(
            r10.copyWith(repeatCount: 2, endAction: EndAction.continuePlaying),
            2,
          );
          await untilPosition(h, sec(10));
          if (stop) {
            await h.engine.stop();
            await h.engine.togglePlay();
            expect(h.engine.loopIndex, 1);
            expect(h.player.pos, sec(4));
          } else {
            await h.engine.togglePlay();
            await playHere(h);
          }
        }
      });
    });

    group('UT-05b 第 7 遍暂停，各做一件再播', () {
      const r7 = PracticeConfig(
        countdownType: CountdownType.seconds,
        countdownSeconds: 3,
        countdownTrigger: CountdownTrigger.firstLoopOnly,
        repeatCount: 7,
      );

      for (final (name, act) in <(String, Future<void> Function(Harness))>[
        (
          '微调 B（画面停在 B）',
          (h) async {
            h.engine.nudgeB(ms(-100));
            await h.engine.seek(h.engine.b!, byUser: false);
          },
        ),
        ('拖过 B', (h) => h.engine.seek(sec(9))),
        ('拖到离 B 不到 0.1 秒', (h) => h.engine.seek(ms(7950))),
      ]) {
        test('$name：从起点先倒计时，还是第 7 遍，不会直接练完', () async {
          final h = await atLoop(r7, 7);
          await h.engine.togglePlay();
          await act(h);
          expect(h.engine.resumeFromStart, isTrue);
          await playFromStart(h, 7, start: sec(4));
          expect(h.engine.phase, PracticePhase.playing);
        });
      }

      test('微调 A：从新的 A 点先倒计时，第 7 遍', () async {
        final h = await atLoop(r7, 7);
        await h.engine.togglePlay();
        h.engine.nudgeA(ms(-100));
        await playFromStart(h, 7, start: ms(3900));
      });

      test('微调 B 以后再拖到 B 前 2 秒：从那里接着放，第 7 遍', () async {
        final h = await atLoop(r7, 7);
        await h.engine.togglePlay();
        h.engine.nudgeB(ms(-100));
        await h.engine.seek(h.engine.b!, byUser: false);
        await h.engine.seek(h.engine.b! - sec(2));
        await playHere(h, loop: 7);
      });

      test('重新设 A（离原来 8 拍）：从新的 A 点先倒计时，第 1 遍', () async {
        final h = await atLoop(r7, 7, grid: true);
        await h.engine.togglePlay();
        h.engine.setA(sec(0));
        await playFromStart(h, 1, start: sec(0));
      });

      test('边放边打开循环、没到 B 就暂停，微调 A 再播：从 A 点开始，设了练 5 遍的正好放 5 遍', () async {
        final h = Harness(config: r7.copyWith(repeatCount: 5));
        h.engine.setLoopEnabled(false);
        h.engine
          ..setA(sec(4))
          ..setB(sec(8));
        await h.engine.seek(sec(2));
        await h.engine.togglePlay();
        await h.run(sec(1));
        h.engine.setLoopEnabled(true);
        await h.run(sec(2));
        await h.engine.togglePlay();
        h.engine.nudgeA(ms(-100));
        h.loops.clear();
        await playFromStart(h, 1, start: ms(3900));
        await untilPhase(h, PracticePhase.finished);
        expect(h.loops.map((e) => e.$2), [1, 2, 3, 4, 5]);
      });
    });

    group('UT-05c 没在循环练习的', () {
      test('没设 A、B，放到 3:00 切走再播：从 3:00 接着放，没有倒计时', () async {
        final h = Harness(config: c7, duration: sec(300));
        await h.engine.togglePlay();
        await untilPosition(h, sec(180));
        await h.engine.stop();
        await playHere(h, loop: 0);
      });

      test('只设了 A，第 2 遍切走再播：从 A 点先倒计时，第 2 遍', () async {
        final h = Harness(config: c7, duration: sec(12));
        h.engine.setA(sec(4));
        await h.engine.togglePlay();
        await untilLoop(h, 2);
        await h.engine.stop();
        await playFromStart(h, 2, start: sec(4));
      });

      test('放着点暂停，设 A 再播：接着放；再暂停、设 B 再播：从 A 点先倒计时，第 1 遍', () async {
        final h = Harness(config: c7);
        await h.engine.togglePlay();
        await h.run(sec(5));
        await h.engine.togglePlay();
        h.engine.setA(sec(2));
        await playHere(h, loop: 0);
        await h.run(sec(1));
        await h.engine.togglePlay();
        h.engine.setB(sec(9));
        await h.run(ms(10));
        await playFromStart(h, 1, start: sec(2));
      });
    });
  });
}

// ------------------------------------------------------------ 工具

/// 等到 [phase]。
Future<void> untilPhase(Harness h, PracticePhase phase) async {
  for (var i = 0; i < 30000; i++) {
    if (h.engine.phase == phase) return;
    await h.run(ms(10));
  }
  fail('没等到 $phase，现在 ${h.engine.phase}');
}

/// 等到真的在放。
Future<void> untilPlaying(Harness h) => untilPhase(h, PracticePhase.playing);

/// 等到第 [loop] 遍在放。
Future<void> untilLoop(Harness h, int loop) async {
  for (var i = 0; i < 30000; i++) {
    if (h.engine.phase == PracticePhase.playing && h.engine.loopIndex == loop) {
      return;
    }
    await h.run(ms(10));
  }
  fail('没等到第 $loop 遍，现在第 ${h.engine.loopIndex} 遍 ${h.engine.phase}');
}

/// 等视频放到 [at] 以后。
Future<void> untilPosition(Harness h, Duration at) async {
  for (var i = 0; i < 60000; i++) {
    if (h.player.pos >= at) return;
    await h.run(ms(10));
  }
  fail('没放到 $at');
}

/// 循环练习（A = 4 秒，B = 8 秒；[segment] 为 1 时 B = 5 秒），放到第 [loop] 遍中间。
/// [grid]：120 BPM 的节拍网格。
Future<Harness> atLoop(
  PracticeConfig config,
  int loop, {
  bool grid = false,
  int beatsPerBar = 8,
  int segment = 4,
}) async {
  final h = Harness(config: config);
  if (grid) h.engine.setGrid(BeatGrid(bpm: 120, beatsPerBar: beatsPerBar));
  h.engine
    ..setA(sec(4))
    ..setB(sec(4 + segment));
  await h.engine.togglePlay();
  await untilLoop(h, loop);
  await h.run(ms(300));
  expect(h.engine.phase, PracticePhase.playing);
  return h;
}

/// 分解练习（120 BPM，A = 4 秒、B = 20 秒，4 个八拍），放到第 [step] 步（从 0 算）第 [loop] 遍中间。
Future<Harness> atStep(PracticeConfig config, int step, int loop) async {
  final h = Harness(config: config);
  h.engine
    ..setGrid(const BeatGrid(bpm: 120))
    ..setA(sec(4))
    ..setB(sec(20));
  await h.engine.togglePlay();
  // 次数"无限"的每步练 3 遍就停下等"下一步"：点下一步过去。
  if (config.repeatCount == 0) {
    for (var i = 0; i < step; i++) {
      await h.engine.jumpStep(1);
    }
  }
  for (var i = 0; i < 30000; i++) {
    if (h.engine.phase == PracticePhase.playing &&
        h.engine.drillStepIndex == step &&
        h.engine.loopIndex == loop) {
      break;
    }
    await h.run(ms(10));
  }
  expect((h.engine.drillStepIndex, h.engine.loopIndex), (step, loop));
  await h.run(ms(300));
  return h;
}

/// 再点播放：从这一遍的起点开始（[countdown] 先倒计时，不然直接放），是第 [loop] 遍。
Future<void> playFromStart(
  Harness h,
  int loop, {
  bool countdown = true,
  Duration? start,
  double? speed,
}) async {
  await h.engine.togglePlay();
  expect(
    h.engine.phase,
    countdown ? PracticePhase.countdown : PracticePhase.playing,
  );
  expect(h.player.pos, start ?? h.engine.startPoint, reason: '从这一遍的起点开始');
  expect(h.engine.loopIndex, loop);
  await untilPlaying(h);
  expect(h.engine.loopIndex, loop);
  if (speed != null) expect(h.engine.currentSpeed, closeTo(speed, 1e-9));
}

/// 再点播放：从停着的地方接着放，不倒计时。
Future<void> playHere(Harness h, {int? loop}) async {
  final at = h.player.pos;
  h.player.seeks.clear();
  await h.engine.togglePlay();
  expect(h.engine.phase, PracticePhase.playing);
  expect(h.player.seeks, isEmpty, reason: '不跳');
  expect(h.player.pos, at);
  if (loop != null) expect(h.engine.loopIndex, loop);
}
