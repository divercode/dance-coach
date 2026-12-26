import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'feat03_eights_test.dart' show FakePlayer, Harness, grid120, ms, sec;
import 'opt03_first_beat_test.dart' as o3;

/// BUG-06 代码审查后补的引擎用例：重新框一段时遍数从头算、倒计时和休息中去掉 A、B、
/// "重来"还没做完就打开循环。

const base = PracticeConfig(countdownType: CountdownType.off);
const twice = PracticeConfig(countdownType: CountdownType.off, repeatCount: 2);

/// 每个命令都要过一会儿才做完的播放器，和真机一样。
class SlowPlayer extends FakePlayer {
  SlowPlayer(super.duration);

  static const Duration delay = Duration(milliseconds: 40);

  @override
  Future<void> play() async {
    await Future<void>.delayed(delay);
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
  group('换到前面重新框一段（重复 2 遍，原来的一段练到第 2 遍）', () {
    /// A=12、B=16，练到第 2 遍开头，然后关掉循环。
    Future<Harness> secondLoop() async {
      final h = Harness(config: twice);
      h.engine
        ..setA(sec(12))
        ..setB(sec(16));
      await h.engine.togglePlay();
      await h.run(sec(5));
      expect(h.engine.loopIndex, 2);
      h.engine.setLoopEnabled(false);
      return h;
    }

    /// 在 [a]、[b] 之间完整练满 2 遍才停。
    Future<void> practicesTwice(Harness h, num a, num b) async {
      await h.run(sec(30));
      expect(h.engine.phase, PracticePhase.finished);
      expect(h.loops.map((e) => e.$2), containsAllInOrder([1, 2]));
      expect(h.player.seeks, [sec(a), sec(a), sec(b)]);
    }

    test('关循环、暂停、设好新的 A 和 B、开循环：从新的 A 练满 2 遍', () async {
      final h = await secondLoop();
      await h.engine.togglePlay();
      await h.engine.seek(sec(4));
      h.engine.setA(sec(4));
      await h.engine.seek(sec(8));
      h.engine
        ..setB(sec(8))
        ..setLoopEnabled(true);
      h.player.seeks.clear();
      h.loops.clear();
      await h.engine.togglePlay();
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.engine.loopIndex, 1);
      await practicesTwice(h, 4, 8);
    });

    test('关循环、边播边设 A、开循环、再设 B：回到新的 A 练满 2 遍', () async {
      final h = await secondLoop();
      await h.engine.seek(sec(2));
      await h.run(sec(1));
      h.engine.setA(sec(3));
      await h.run(sec(1));
      h.engine.setLoopEnabled(true);
      await h.run(sec(2));
      h.player.seeks.clear();
      h.loops.clear();
      h.engine.setB(sec(6));
      await practicesTwice(h, 3, 6);
    });

    test('关着循环用 setRange 换一段也一样', () async {
      final h = await secondLoop();
      await h.engine.seek(sec(2));
      h.engine
        ..setRange(sec(4), sec(8))
        ..setLoopEnabled(true);
      h.player.seeks.clear();
      h.loops.clear();
      await practicesTwice(h, 4, 8);
    });
  });

  group('倒计时、休息中去掉 A、B', () {
    const counting = PracticeConfig(
      countdownType: CountdownType.seconds,
      countdownSeconds: 3,
      repeatCount: 1,
    );

    for (final (name, config, remove, at) in [
      ('倒计时中清除', counting, (PracticeEngine e) => e.clearAB(), sec(1)),
      (
        '倒计时中只留 A',
        counting,
        (PracticeEngine e) => e.setRange(sec(12), null),
        sec(1),
      ),
      (
        '休息中清除',
        twice.copyWith(repeatCount: 2, restSeconds: 3),
        (PracticeEngine e) => e.clearAB(),
        sec(5),
      ),
    ]) {
      test('$name：数完接着往后播，再设好一段从头算遍数', () async {
        final h = Harness(config: config);
        h.engine
          ..setA(sec(8))
          ..setB(sec(12));
        await h.engine.togglePlay();
        await h.run(at);
        expect(
          h.engine.phase,
          anyOf(PracticePhase.countdown, PracticePhase.resting),
        );
        remove(h.engine);
        h.player.seeks.clear();
        await h.run(sec(9));
        expect(h.engine.phase, PracticePhase.playing);
        expect(h.player.seeks, isEmpty, reason: '没有段了，不跳回');
        expect(h.engine.loopIndex, 0);

        h.loops.clear();
        h.engine
          ..setA(sec(9))
          ..setB(sec(11));
        await h.run(ms(50));
        expect(h.player.seeks, [sec(9)]);
        await h.run(sec(20));
        expect(h.engine.phase, PracticePhase.finished);
        expect(h.engine.loopIndex, config.repeatCount);
      });
    }

    test('倒计时中清除：节拍器按视频真正停着的地方准备第一拍，不当成从 0 开始', () async {
      final h = Harness(config: counting);
      h.engine
        ..setGrid(grid120)
        ..setA(sec(8.5))
        ..setB(sec(12));
      await h.engine.togglePlay();
      expect(h.engine.plannedStart!.from, sec(8.5));
      h.engine.clearAB();
      expect(h.engine.plannedStart!.from, sec(8.5));
      expect(h.player.pos, sec(8.5));
    });

    test('提前发了播放命令以后清除、再取消：回到倒计时时停着的地方，不跳到片头', () async {
      final h = Harness(config: counting);
      h.engine
        ..startLatency = ((_) => ms(200))
        ..setA(sec(8))
        ..setB(sec(12));
      await h.engine.togglePlay();
      await h.run(ms(2900));
      expect(h.player.playing, isTrue, reason: '已经提前起播');
      h.engine.clearAB();
      await h.engine.togglePlay();
      expect(h.engine.phase, PracticePhase.idle);
      expect(h.player.pos, sec(8));
    });

    test('休息中清除，后面还要按拍倒计时：报的数和视频位置对得上', () {
      fakeAsync((async) {
        final s = o3.Sim(async);
        s.engine.updateConfig(
          const PracticeConfig(
            countdownType: CountdownType.beats,
            countdownBeats: 4,
            restSeconds: 2,
          ),
        );
        // A 在第 4 拍后半拍：念的数、最后一下到起播的间隔都和从 0 开始不一样。
        s.engine
          ..setA(sec(9.75))
          ..setB(sec(12));
        s.engine.togglePlay();
        s.run(sec(5));
        expect(s.engine.phase, PracticePhase.resting);
        s.engine.clearAB();
        s.heard.clear();
        s.run(sec(2));
        expect(s.engine.phase, PracticePhase.countdown);
        expect(s.engine.countdownNumberList, [1, 2, 3, 4]);
        s.run(sec(5));
        expect(s.engine.phase, PracticePhase.playing);
        expect(s.heard.first.$2, 5);
        for (final (n, off) in s.offsets()) {
          expect(off.abs(), lessThanOrEqualTo(15), reason: '"$n" 偏了 ${off}ms');
        }
      });
    });
  });

  test('循环关着时点"重来"，还没做完就打开循环：照样循环', () {
    fakeAsync((async) {
      final player = SlowPlayer(sec(60));
      final engine = PracticeEngine(
        player,
        config: base,
        clock: () => async.elapsed,
      );
      void run(Duration wall) {
        final end = async.elapsed + wall;
        while (async.elapsed < end) {
          player.advance(ms(10));
          async.elapse(ms(10));
          engine.tick(async.elapsed);
        }
      }

      engine
        ..setA(sec(2))
        ..setB(sec(4));
      engine.togglePlay();
      run(sec(1));
      engine.setLoopEnabled(false);
      engine.restart();
      run(ms(20));
      engine.setLoopEnabled(true);
      run(sec(1));
      expect(engine.phase, PracticePhase.playing);
      player.seeks.clear();
      run(sec(4));
      expect(player.seeks, isNotEmpty, reason: '过了 B 要回到 A');
      expect(player.seeks, everyElement(sec(2)));
      expect(engine.loopIndex, 1);
      engine.dispose();
      async.elapse(sec(1));
    });
  });
}
