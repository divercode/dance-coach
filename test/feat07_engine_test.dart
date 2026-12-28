import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'feat03_eights_test.dart' show FakePlayer, Harness, grid120, ms, sec;
import 'opt03_first_beat_test.dart' as o3;

/// FEAT-07 引擎加的两样东西：`looping`、`rewait`（倒计时、休息中按"退"），
/// 以及换段、退、进、重来、换步、循环跳回之后节拍器不重复念、不漏念第一拍（UT-07）。

const off = PracticeConfig(countdownType: CountdownType.off);
const counting = PracticeConfig(
  countdownType: CountdownType.seconds,
  countdownSeconds: 3,
);

/// 每个命令都要过 40ms 才做完的播放器，和真机一样。
class SlowPlayer extends FakePlayer {
  SlowPlayer(super.duration);

  int plays = 0;
  static const Duration delay = Duration(milliseconds: 40);

  @override
  Future<void> play() async {
    await Future<void>.delayed(delay);
    plays++;
    await super.play();
  }

  @override
  Future<void> pause() async {
    await Future<void>.delayed(delay);
    await super.pause();
  }

  @override
  Future<void> seekTo(Duration position) async {
    await Future<void>.delayed(delay);
    await super.seekTo(position);
  }
}

class _SlowO3 extends o3.FakePlayer {
  _SlowO3(super.clock, this.delay);

  final Duration delay;

  Future<void> _wait() async {
    if (delay > Duration.zero) await Future<void>.delayed(delay);
  }

  @override
  Future<void> play() async {
    await _wait();
    await super.play();
  }

  @override
  Future<void> pause() async {
    await _wait();
    await super.pause();
  }

  @override
  Future<void> seekTo(Duration p) async {
    await _wait();
    await super.seekTo(p);
  }
}

/// 同样是引擎接上节拍器，播放、暂停、跳转的命令要过 [command] 才做完。
class SlowSim extends o3.Sim {
  SlowSim(
    super.async, {
    super.config,
    super.leadMs,
    super.frame,
    required this.command,
  });

  final Duration command;

  late final _SlowO3 _slow = _SlowO3(() => async.elapsed, command);

  @override
  o3.FakePlayer get player => _slow;
}

void main() {
  group('looping', () {
    test('设了 A、B 开着循环是 true；关循环、没有 A 和 B 是 false', () {
      final h = Harness(config: off);
      expect(h.engine.looping, isFalse);
      h.engine.setRange(sec(4), sec(8));
      expect(h.engine.looping, isTrue);
      h.engine.setLoopEnabled(false);
      expect(h.engine.looping, isFalse);
    });

    test('练完继续往后播：过了 B 就是 false，重来又是 true', () async {
      final h = Harness(
        config: const PracticeConfig(
          countdownType: CountdownType.off,
          repeatCount: 1,
          endAction: EndAction.continuePlaying,
        ),
      );
      h.engine.setRange(sec(4), sec(8));
      await h.engine.togglePlay();
      await h.run(sec(2));
      expect(h.engine.looping, isTrue);
      await h.run(sec(4));
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.engine.practiceMode, isTrue);
      expect(h.engine.looping, isFalse);
      await h.engine.restart();
      expect(h.engine.looping, isTrue);
    });
  });

  group('rewait：倒计时、休息中重新等当前这一遍', () {
    test('倒计时中：从头数，停在起点，遍数不变', () async {
      final h = Harness(config: counting);
      h.engine.setRange(sec(4), sec(8));
      await h.engine.togglePlay();
      await h.run(sec(2.5));
      expect(h.engine.countdownRemaining, 1);
      await h.engine.rewait();
      expect(h.engine.phase, PracticePhase.countdown);
      expect(h.engine.countdownRemaining, 3);
      expect(h.engine.loopIndex, 1);
      expect(h.player.pos, sec(4));
      await h.run(sec(2.9));
      expect(h.engine.phase, PracticePhase.countdown);
      await h.run(ms(200));
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.ticks, [3, 2, 1, 3, 2, 1]);
    });

    test('第 2 遍前的休息中：重新歇满，还是第 2 遍，练满 2 遍才停', () async {
      final h = Harness(
        config: const PracticeConfig(
          countdownType: CountdownType.off,
          repeatCount: 2,
          restSeconds: 3,
        ),
      );
      h.engine.setRange(sec(4), sec(8));
      await h.engine.togglePlay();
      await h.run(sec(6));
      expect(h.engine.phase, PracticePhase.resting);
      expect(h.engine.loopIndex, 2);
      await h.engine.rewait();
      expect(h.engine.phase, PracticePhase.resting);
      expect(h.engine.restRemaining, 3);
      expect(h.engine.loopIndex, 2);
      await h.run(sec(2.9));
      expect(h.engine.phase, PracticePhase.resting);
      await h.run(ms(200));
      expect(h.engine.phase, PracticePhase.playing);
      await h.run(sec(5));
      expect(h.engine.phase, PracticePhase.finished);
      expect(h.loops, [(0, 1), (0, 2)]);
    });

    test('休息完还要倒计时：先重新歇，再重新数', () async {
      final h = Harness(config: counting.copyWith(restSeconds: 2));
      h.engine.setRange(sec(4), sec(8));
      await h.engine.togglePlay();
      await h.run(sec(8.5));
      expect(h.engine.phase, PracticePhase.resting);
      await h.engine.rewait();
      await h.run(sec(1.9));
      expect(h.engine.phase, PracticePhase.resting);
      await h.run(ms(200));
      expect(h.engine.phase, PracticePhase.countdown);
      await h.engine.rewait();
      expect(h.engine.phase, PracticePhase.countdown);
      expect(h.engine.countdownRemaining, 3);
      await h.run(sec(3.1));
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.engine.loopIndex, 2);
    });

    test('分解练习第 2 步的倒计时中：还是这一步，停在这一步的起点', () async {
      final h = Harness(
        config: counting.copyWith(drillMode: DrillMode.each, repeatCount: 1),
      );
      h.engine.setGrid(grid120);
      h.engine.setRange(sec(4), sec(12));
      expect(h.engine.drillPlan.length, 3); // 每个八拍各一步，最后连起来
      await h.engine.togglePlay();
      await h.run(sec(8));
      expect(h.engine.phase, PracticePhase.countdown);
      expect(h.engine.drillStepIndex, 1);
      await h.engine.rewait();
      expect(h.engine.phase, PracticePhase.countdown);
      expect(h.engine.drillStepIndex, 1);
      expect(h.engine.loopIndex, 1);
      expect(h.player.pos, sec(8));
      await h.run(sec(4));
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.engine.drillStepIndex, 1);
      await h.run(sec(15));
      expect(h.engine.phase, PracticePhase.finished);
      expect(h.loops, [(0, 1), (1, 1), (2, 1)]);
    });

    test('提前进入：停在 A 前面那一段的开头', () async {
      final h = Harness(config: counting.copyWith(leadInSeconds: 1));
      h.engine.setRange(sec(4), sec(8));
      await h.engine.togglePlay();
      await h.run(sec(1));
      await h.engine.rewait();
      expect(h.player.pos, sec(3));
    });

    test('休息中把休息改成 0 秒再按：不用等，直接开始这一遍', () async {
      final h = Harness(config: off.copyWith(restSeconds: 5));
      h.engine.setRange(sec(4), sec(8));
      await h.engine.togglePlay();
      await h.run(sec(5));
      expect(h.engine.phase, PracticePhase.resting);
      await h.engine.updateConfig(off);
      await h.engine.rewait();
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.engine.loopIndex, 2);
      expect(h.player.playing, isTrue);
    });

    test('播放中、暂停、停下时什么都不做', () async {
      final h = Harness(config: off);
      h.engine.setRange(sec(4), sec(8));
      await h.engine.rewait();
      expect(h.engine.phase, PracticePhase.idle);
      expect(h.player.seeks, isEmpty);
      await h.engine.togglePlay();
      await h.run(sec(1));
      h.player.seeks.clear();
      await h.engine.rewait();
      expect(h.engine.phase, PracticePhase.playing);
      await h.engine.togglePlay();
      await h.engine.rewait();
      expect(h.engine.phase, PracticePhase.paused);
      expect(h.player.seeks, isEmpty);
    });

    for (final resting in [false, true]) {
      test('${resting ? '休息' : '倒计时'}中视频已经提前起播时按：停回起点，等完再起播一次，不会卡住', () {
        fakeAsync((async) {
          final player = SlowPlayer(sec(120));
          final engine = PracticeEngine(
            player,
            config: resting ? off.copyWith(restSeconds: 3) : counting,
            clock: () => async.elapsed,
          );
          engine.startLatency = (_) => ms(300);
          engine.setRange(sec(4), sec(8));
          void run(Duration d) {
            for (var t = Duration.zero; t < d; t += ms(10)) {
              async.elapse(ms(10));
              player.advance(ms(10));
              engine.tick(async.elapsed);
            }
          }

          engine.togglePlay();
          final wait = resting
              ? PracticePhase.resting
              : PracticePhase.countdown;
          for (var i = 0; i < 2000 && engine.phase != wait; i++) {
            run(ms(10));
          }
          expect(engine.phase, wait);
          final before = player.plays;
          for (var i = 0; i < 1000 && player.plays == before; i++) {
            run(ms(10));
          }
          expect(engine.phase, wait, reason: '提前起播时还在等');
          expect(player.playing, isTrue);
          final loop = engine.loopIndex;

          engine.rewait();
          run(ms(200));
          expect(engine.phase, wait);
          expect(player.playing, isFalse);
          expect(player.pos, sec(4));
          expect(engine.loopIndex, loop);
          run(sec(4));
          expect(engine.phase, PracticePhase.playing);
          expect(player.playing, isTrue);
          expect(player.plays, before + 2);
          expect(player.pos, greaterThan(sec(4)));
        });
      });
    }

    test('还在停、还在跳的时候，不给节拍器旧的开始时刻', () {
      fakeAsync((async) {
        final player = SlowPlayer(sec(120));
        final engine = PracticeEngine(
          player,
          config: counting,
          clock: () => async.elapsed,
        );
        engine.setRange(sec(4), sec(8));
        engine.togglePlay();
        for (var i = 0; i < 100; i++) {
          async.elapse(ms(10));
          engine.tick(async.elapsed);
        }
        final serial = engine.plannedStart!.serial;
        engine.rewait();
        async.elapse(ms(10));
        expect(engine.plannedStart, isNull);
        async.elapse(ms(200));
        expect(engine.plannedStart!.serial, serial + 1);
        expect(engine.plannedStart!.at, greaterThan(async.elapsed + sec(2)));
      });
    });
  });

  // ------------------------------------------------------------ UT-07

  /// 从 [from] 起，视频播到的每一拍都正好念一个字（前后差不到 60ms），没有多念的。
  void expectEachBeatOnce(o3.Sim s, {required Duration from}) {
    final left = s.heard.where((h) => h.$1 >= from).toList();
    final heard = [...left];
    for (final (t, n) in s.crossings.where((c) => c.$1 >= from)) {
      final i = left.indexWhere((h) => h.$2 == n && (h.$1 - t).abs() <= ms(60));
      // 收尾时最后一拍可能还没念到
      if (i == -1 && s.now - t < ms(60)) continue;
      expect(i, isNot(-1), reason: '视频在 $t 播到"$n"，没有念。听到的：$heard');
      left.removeAt(i);
    }
    left.removeWhere((h) => s.now - h.$1 < ms(60));
    expect(left, isEmpty, reason: '多念了');
  }

  /// 和界面一样：播放中退、进一个八拍。
  void moveTo(o3.Sim s, Duration target) {
    s.engine.seek(target);
    s.driver
      ..jumped()
      ..prime(
        grid: s.grid,
        settings: s.settings,
        from: target,
        at: s.now + s.engine.jumpLead,
        speed: s.engine.currentSpeed,
        serial: s.engine.startSerial,
        now: s.now,
        until: s.engine.loopB,
      );
  }

  group('UT-07 节拍器不重复念、不漏念第一拍', () {
    test('倒计时中按"退"：不管按在哪一刻，"1"只念一次、不晚', () {
      // 最后 0.4 秒每 20ms 试一次：第一拍的字这时可能已经提前念了。
      for (var at = 2600; at < 3000; at += 20) {
        fakeAsync((async) {
          final s = o3.Sim(async, config: counting, leadMs: 40);
          s.engine.setRange(sec(8), sec(12));
          s.engine.togglePlay();
          s.run(ms(at));
          expect(s.engine.phase, PracticePhase.countdown, reason: '$at');
          final pressed = s.now;
          s.engine.rewait();
          s.run(sec(5));
          expect(s.engine.phase, PracticePhase.playing);
          // 按之前已经念出去的收不回来，只看重新数完那一次。
          final ones = s.heard.where(
            (h) => h.$2 == 1 && h.$1 > pressed + sec(1),
          );
          expect(ones.length, 1, reason: '按在 $at：${s.heard}');
          final begin = s.crossings.firstWhere((c) => c.$1 > pressed);
          expect(begin.$2, 1);
          expect(
            (ones.single.$1 - begin.$1).inMilliseconds.abs(),
            lessThanOrEqualTo(15),
            reason: '按在 $at',
          );
        });
      }
    });

    test('休息中按"退"：重新歇完，"1"只念一次、不晚', () {
      var tried = 0;
      for (var at = 0; at < 1000; at += 50) {
        fakeAsync((async) {
          final s = o3.Sim(
            async,
            config: off.copyWith(restSeconds: 1),
            leadMs: 40,
          );
          s.engine.setRange(sec(8), sec(12));
          s.engine.togglePlay();
          s.run(sec(3));
          while (s.engine.phase != PracticePhase.resting) {
            s.run(ms(10));
          }
          s.run(ms(at));
          if (s.engine.phase != PracticePhase.resting) return;
          tried++;
          s.engine.rewait();
          final pressed = s.now;
          s.run(sec(4));
          expect(s.engine.phase, PracticePhase.playing);
          final ones = s.heard.where(
            (h) => h.$2 == 1 && h.$1 > pressed + ms(500),
          );
          expect(ones.length, 1, reason: '休息 ${at}ms 时按：${s.heard}');
          final begin = s.crossings.firstWhere((c) => c.$1 > pressed);
          expect(
            (ones.single.$1 - begin.$1).inMilliseconds.abs(),
            lessThanOrEqualTo(15),
            reason: '休息 ${at}ms 时按',
          );
        });
      }
      expect(tried, greaterThanOrEqualTo(18));
    });

    test('播放中退、进一个八拍：跳到的"1"和后面每一拍都念，而且只念一次', () {
      // 从刚过"1"一直试到快到下一个"1"。
      for (var past = 20; past < 3900; past += 150) {
        for (final target in [8, 12, 16]) {
          fakeAsync((async) {
            final s = o3.Sim(async, config: off);
            s.engine.setRange(sec(4), sec(40));
            s.engine.togglePlay();
            s.run(sec(8) + ms(past)); // 播到 12 秒多一点
            expect(s.engine.phase, PracticePhase.playing);
            final pressed = s.now;
            final before = s.heard.length; // 按之前已经念出去的收不回来
            moveTo(s, sec(target));
            s.run(sec(5));
            final ones = s.heard
                .skip(before)
                .where((h) => h.$2 == 1 && h.$1 < pressed + ms(200));
            expect(
              ones.length,
              1,
              reason: '过了 ${past}ms 跳到 $target，听到的：${s.heard}',
            );
            expectEachBeatOnce(s, from: pressed + ms(250));
          });
        }
      }
    });

    test('播放中退：循环照常，遍数不变，之后每一拍都对', () {
      fakeAsync((async) {
        final s = o3.Sim(async, config: off.copyWith(repeatCount: 3));
        s.engine.setRange(sec(8), sec(16));
        s.engine.togglePlay();
        s.run(sec(10)); // 第 2 遍，播到 10 秒左右
        expect(s.engine.loopIndex, 2);
        final pressed = s.now;
        moveTo(s, sec(8));
        s.run(sec(7));
        expect(s.engine.loopIndex, 2);
        s.run(sec(10));
        expect(s.engine.phase, PracticePhase.finished);
        expect(s.engine.loopIndex, 3);
        expectEachBeatOnce(s, from: pressed + ms(250));
      });
    });

    test('练着换段（换 A、B 再从头开始）：新的"1"只念一次、不晚', () {
      for (final config in [off, counting, off.copyWith(leadInSeconds: 1)]) {
        for (var past = 0; past < 3900; past += 130) {
          fakeAsync((async) {
            final s = o3.Sim(async, config: config);
            s.engine.setRange(sec(8), sec(12));
            s.engine.togglePlay();
            s.run(ms(50));
            while (s.engine.phase != PracticePhase.playing) {
              s.run(ms(10));
            }
            s.run(ms(past));
            final pressed = s.now;
            s.engine.setRange(sec(12), sec(16));
            s.driver.jumped();
            s.engine.restart();
            s.run(sec(8));
            final begin = s.crossings.firstWhere(
              (c) => c.$1 > pressed + ms(20) && c.$2 == 1,
            );
            final ones = s.heard.where(
              (h) =>
                  h.$2 == 1 &&
                  h.$1 > pressed &&
                  (h.$1 - begin.$1).abs() < ms(400),
            );
            expect(ones.length, 1, reason: '过了 $past：${s.heard}');
            expect(
              (ones.single.$1 - begin.$1).inMilliseconds.abs(),
              lessThanOrEqualTo(15),
              reason: '过了 $past',
            );
          });
        }
      }
    });

    test('jumped：排好还没响的第一拍也取消', () {
      fakeAsync((async) {
        final fired = <int>[];
        final d = MetronomeDriver((_, _, n) => fired.add(n));
        d.prime(
          grid: grid120,
          settings: const MetronomeSettings(enabled: true),
          from: sec(8),
          at: ms(1000),
          speed: 1,
          serial: 1,
          now: Duration.zero,
        );
        d.jumped();
        async.elapse(sec(3));
        expect(fired, isEmpty);
      });
    });
  });

  // ------------------------------------------------------------ 审查意见、产品决定 3、5

  /// 按下以后听到的（[skip] 是按下前已经念出去的个数）：视频回到"1"时正好念一次，
  /// 差不到 15ms，后面每一拍也都正好念一次。
  void expectFreshOne(
    SlowSim s, {
    required int skip,
    required Duration pressed,
    required String reason,
  }) {
    // 命令还没做完时，视频在老地方多走的那一点不算
    final begin = s.crossings.firstWhere(
      (c) => c.$1 > pressed + s.command && c.$2 == 1,
      orElse: () => fail('$reason：视频没有回到"1"'),
    );
    final heard = s.heard.skip(skip).toList();
    final ones = heard.where(
      (h) => h.$2 == 1 && (h.$1 - begin.$1).abs() < sec(2),
    );
    expect(ones.length, 1, reason: '$reason，听到的：$heard');
    expect(
      (ones.single.$1 - begin.$1).inMilliseconds.abs(),
      lessThanOrEqualTo(15),
      reason: '$reason，听到的：$heard',
    );
    expectEachBeatOnce(s, from: begin.$1 - ms(5));
  }

  group('重来、换步：上一遍排好的跳回不要了', () {
    test('离 B 不到 1 秒时重来："1"照常念一次，不多不少', () {
      for (var left = 950; left > 0; left -= 50) {
        fakeAsync((async) {
          final s = SlowSim(async, config: off, command: ms(20));
          s.engine.startLatency = (_) => s.command;
          s.engine.setRange(sec(8), sec(12));
          s.engine.togglePlay();
          s.run(ms(4020 - left));
          final (pressed, skip) = (s.now, s.heard.length);
          s.driver.jumped();
          s.engine.restart();
          s.run(sec(3));
          expect(s.engine.loopIndex, 1);
          expectFreshOne(
            s,
            skip: skip,
            pressed: pressed,
            reason: '离 B 还有 $left 毫秒',
          );
        });
      }
    });

    for (final (name, delta, a) in [('下一步', 1, 16), ('上一步', -1, 8)]) {
      test('离这一步结束不到 1 秒时点"$name"："1"照常念一次', () {
        for (var left = 950; left > 0; left -= 50) {
          fakeAsync((async) {
            final s = SlowSim(
              async,
              config: off.copyWith(drillMode: DrillMode.each, repeatCount: 2),
              command: ms(20),
            );
            s.engine.startLatency = (_) => s.command;
            s.engine.setRange(sec(8), sec(20));
            s.engine.jumpStep(1); // 停在第 2 步，12～16 秒
            s.run(ms(100));
            s.engine.togglePlay();
            s.run(ms(4020 - left));
            expect(s.engine.drillStepIndex, 1);
            final (pressed, skip) = (s.now, s.heard.length);
            s.driver.jumped();
            s.engine.jumpStep(delta);
            s.run(sec(3));
            expect(s.engine.drillStepIndex, 1 + delta);
            expect(s.engine.loopIndex, 1);
            expect(s.player.pos, greaterThan(sec(a + 2)));
            expectFreshOne(
              s,
              skip: skip,
              pressed: pressed,
              reason: '还剩 $left 毫秒点$name',
            );
          });
        }
      });
    }
  });

  group('视频已经提前起播（休息、倒计时快完）时按：不会停着不走', () {
    final waits = [
      ('休息', 2000, off.copyWith(restSeconds: 2)),
      (
        '倒计时',
        3000,
        counting.copyWith(countdownTrigger: CountdownTrigger.everyLoop),
      ),
    ];
    for (final (name, position, press) in [
      ('下一步', 12.3, (PracticeEngine e) => e.jumpStep(1)),
      ('重来', 8.3, (PracticeEngine e) => e.restart()),
    ]) {
      for (final (wait, length, config) in waits) {
        test('$wait剩一点点时点"$name"', () {
          for (final left in [300, 90, 50, 20]) {
            fakeAsync((async) {
              final s = SlowSim(
                async,
                config: config.copyWith(
                  drillMode: DrillMode.each,
                  repeatCount: 2,
                ),
                command: ms(20),
              );
              s.engine.startLatency = (_) => ms(100);
              s.engine.setRange(sec(8), sec(20));
              s.engine.togglePlay();
              while (s.engine.loopIndex < 2 ||
                  s.engine.phase == PracticePhase.playing) {
                s.run(ms(1));
              }
              s.run(ms(length - left));
              expect(s.engine.phase, isNot(PracticePhase.playing));
              s.driver.jumped();
              press(s.engine);
              s.run(ms(wait == '休息' ? 1000 : 4000));
              final reason = '还剩 $left 毫秒';
              expect(s.engine.phase, PracticePhase.playing, reason: reason);
              expect(s.player.playing, isTrue, reason: reason);
              expect(s.player.pos, greaterThan(sec(position)), reason: reason);
            });
          }
        });
      }
    }

    test('最后一步休息剩 50 毫秒点"下一步"：练完；再点播放照常播', () {
      fakeAsync((async) {
        final s = SlowSim(
          async,
          config: off.copyWith(
            drillMode: DrillMode.each,
            repeatCount: 2,
            restSeconds: 2,
          ),
          command: ms(20),
        );
        s.engine.startLatency = (_) => ms(100);
        s.engine.setRange(sec(8), sec(16));
        // 最后一步是两个八拍连起来，8～16 秒
        s.engine.jumpStep(1);
        s.engine.jumpStep(1);
        s.engine.togglePlay();
        s.run(sec(1));
        expect(s.engine.drillStepIndex, 2);
        while (s.engine.phase != PracticePhase.resting) {
          s.run(ms(1));
        }
        s.run(ms(1950));
        s.engine.jumpStep(1);
        s.run(ms(200));
        expect(s.engine.phase, PracticePhase.finished);
        expect(s.player.playing, isFalse);
        s.engine.togglePlay();
        s.run(sec(1));
        expect(s.engine.phase, PracticePhase.playing);
        expect(s.player.playing, isTrue);
        expect(s.player.pos, greaterThan(sec(8.5)));
      });
    });
  });

  group('循环跳回 A，跳转命令要几毫秒才做完', () {
    for (final (name, b, length, config) in [
      ('一直循环', 12, 61, off),
      ('重复 4 遍', 12, 15, off.copyWith(repeatCount: 4)),
      ('分解练习', 20, 45, off.copyWith(drillMode: DrillMode.each, repeatCount: 2)),
    ]) {
      test('$name：每一拍都只念一次', () {
        for (final command in [0, 5, 10, 15, 20, 45]) {
          for (final frame in [10, 17]) {
            for (final leadMs in [0, 40, 200, 400]) {
              fakeAsync((async) {
                final s = SlowSim(
                  async,
                  config: config,
                  command: ms(command),
                  leadMs: leadMs,
                  frame: ms(frame),
                );
                s.player.seekLatency = ms(60);
                s.player.latency = ms(60);
                s.engine.startLatency = (_) => ms(60 + command);
                s.engine.setRange(sec(8), sec(b));
                s.engine.togglePlay();
                s.run(sec(length)); // 最后一遍还没练完
                expect(s.engine.phase, PracticePhase.playing);
                if (config == off) {
                  expect(s.engine.loopIndex, greaterThanOrEqualTo(15));
                }
                final reason = '命令 $command 毫秒、每帧 $frame 毫秒、提前量 $leadMs';
                final ones = s.heard.where((h) => h.$2 == 1).toList();
                for (var i = 1; i < ones.length; i++) {
                  expect(
                    ones[i].$1 - ones[i - 1].$1,
                    greaterThan(sec(3)),
                    reason: '$reason：第 $i 声"一"念重了',
                  );
                }
                expectEachBeatOnce(s, from: Duration.zero);
              });
            }
          }
        }
      });
    }
  });

  test('A～B 末尾不满一个八拍，点"进"跳到那里："1"只念一次', () {
    for (final leadMs in [0, 40, 200, 400]) {
      for (var at = 500; at < 3500; at += 125) {
        fakeAsync((async) {
          final s = SlowSim(
            async,
            config: off,
            command: ms(20),
            leadMs: leadMs,
            frame: ms(17),
          );
          s.player.seekLatency = ms(60);
          s.engine.startLatency = (_) => ms(80);
          s.engine.setRange(sec(8), sec(13));
          s.engine.togglePlay();
          s.run(ms(at));
          final (pressed, skip) = (s.now, s.heard.length);
          moveTo(s, sec(12));
          async.elapse(s.command); // 命令做完前，界面不驱动节拍器
          s.run(sec(1.6));
          // 1 秒多以后又跳回 8 秒，那个"1"不算
          final ones = s.heard
              .skip(skip)
              .where((h) => h.$2 == 1 && h.$1 < pressed + ms(700));
          expect(
            ones.length,
            1,
            reason: '提前量 $leadMs，播了 $at 毫秒时点：${s.heard.skip(skip)}',
          );
        });
      }
    }
  });

  test('连点 3 下换段：排着队的重来只做最后一次', () {
    fakeAsync((async) {
      final s = SlowSim(async, config: off, command: ms(20), leadMs: 450);
      s.engine.setRange(sec(8), sec(12));
      s.engine.togglePlay();
      s.run(sec(2));
      s.player.seekCalls.clear();
      for (final a in [12, 16, 20]) {
        s.engine.setRange(sec(a), sec(a + 4));
        s.driver.jumped();
        s.engine.restart();
        s.run(ms(200));
      }
      s.run(sec(1.4));
      expect(s.engine.phase, PracticePhase.playing);
      expect(s.engine.loopIndex, 1);
      expect(s.player.playing, isTrue);
      expect(s.player.pos, greaterThan(sec(20)));
      expect(s.player.seekCalls.map((c) => c.$2), [sec(12), sec(20)]);
    });
  });

  group('关掉渐进加速，速度马上回到设置里的', () {
    for (final playing in [true, false]) {
      test(playing ? '播放中关' : '停下以后关', () async {
        final h = Harness(config: off.copyWith(trainerEnabled: true));
        h.engine.setRange(sec(4), sec(8));
        await h.engine.togglePlay();
        await h.run(sec(1));
        expect(h.engine.currentSpeed, 0.6);
        // 改别的设置，速度不动
        await h.engine.updateConfig(h.engine.config.copyWith(restSeconds: 3));
        expect(h.engine.currentSpeed, 0.6);
        if (!playing) await h.engine.stop();
        await h.engine.updateConfig(
          h.engine.config.copyWith(trainerEnabled: false),
        );
        expect(h.engine.currentSpeed, 1.0);
        expect(h.player.speed, 1.0);
      });
    }
  });
}
