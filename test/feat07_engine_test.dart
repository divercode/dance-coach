import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'feat03_eights_test.dart' show FakePlayer, Harness, grid120, ms, sec;
import 'opt03_first_beat_test.dart' as o3;

/// FEAT-07 引擎加的两样东西：`looping`、`rewait`（倒计时、休息中按"退"），
/// 以及换段、退、进之后节拍器不重复念、不漏念第一拍（UT-07）。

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
      final h = Harness(
        config: counting.copyWith(
          restSeconds: 2,
        ),
      );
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
        config: counting.copyWith(
          drillMode: DrillMode.each,
          repeatCount: 1,
        ),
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
      final i = left.indexWhere(
        (h) => h.$2 == n && (h.$1 - t).abs() <= ms(60),
      );
      // 收尾时最后一拍可能还没念到
      if (i == -1 && s.now - t < ms(60)) continue;
      expect(i, isNot(-1), reason: '视频在 $t 播到"$n"，没有念。听到的：$heard');
      left.removeAt(i);
    }
    left.removeWhere((h) => s.now - h.$1 < ms(60));
    expect(left, isEmpty, reason: '多念了');
  }

  group('UT-07 节拍器不重复念、不漏念第一拍', () {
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
}
