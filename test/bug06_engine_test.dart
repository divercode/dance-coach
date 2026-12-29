import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'feat03_eights_test.dart' show Harness, grid120, ms, sec;
import 'opt03_first_beat_test.dart' as o3;

/// BUG-06 2.1、2.2：A、B 两点都有、循环开着，就循环（UT-01～UT-10）。

const base = PracticeConfig(countdownType: CountdownType.off);

/// 点播放（还没有 A、B，进入自由播放），播到 [until]。
Future<Harness> playing(
  num until, {
  PracticeConfig config = base,
  Duration duration = const Duration(seconds: 120),
}) async {
  final h = Harness(config: config, duration: duration);
  await h.engine.togglePlay();
  await h.run(sec(until));
  expect(h.engine.phase, PracticePhase.playing);
  h.player.seeks.clear();
  h.loops.clear();
  return h;
}

/// 视频离 [at] 不到 [within]。
void near(Harness h, num at, {int within = 60}) => expect(
  (h.player.pos - sec(at)).inMilliseconds.abs(),
  lessThanOrEqualTo(within),
  reason: '视频在 ${h.player.pos}，应该在 $at 秒附近',
);

void main() {
  group('UT-01 边播边设', () {
    test('设 A 再设 B：画面不停，播到 B 回到 A，连着循环', () async {
      final h = await playing(5);
      h.engine.setA(sec(5));
      await h.run(sec(4));
      // 点得比真正的结尾早一点：B 在前面 1 秒。
      h.engine.setB(sec(10));
      await h.run(ms(500));
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.player.seeks, isEmpty, reason: '还没到 B，画面不动');
      expect(h.engine.loopIndex, 0, reason: '这半遍不算');
      near(h, 9.5);

      await h.run(ms(600));
      expect(h.player.seeks, [sec(5)]);
      expect(h.engine.loopIndex, 1);
      await h.run(sec(5));
      expect(h.engine.loopIndex, 2);
      await h.run(sec(5));
      expect(h.engine.loopIndex, 3);
      expect(h.player.seeks, [sec(5), sec(5), sec(5)]);
      expect(h.player.playing, isTrue);
    });

    test('先设 B 再设 A 也一样', () async {
      final h = await playing(5);
      h.engine.setB(sec(8));
      await h.run(sec(1));
      h.engine.setA(sec(4));
      await h.run(ms(2100));
      expect(h.player.seeks, [sec(4)]);
      expect(h.engine.loopIndex, 1);
    });

    test('微调也算设点：在跟拍播放里微调 A，转成循环', () async {
      final h = Harness(config: base);
      h.engine
        ..setA(sec(4))
        ..setB(sec(8));
      await h.engine.playFree();
      await h.run(sec(1));
      h.engine.nudgeA(ms(100));
      await h.run(ms(7200));
      expect(h.player.seeks.last, ms(4100));
      expect(h.engine.loopIndex, 1);
    });
  });

  test('UT-02：已经过了 B 再设 B，马上回到 A', () async {
    final h = await playing(10);
    h.engine
      ..setA(sec(4))
      ..setB(sec(8));
    await h.run(ms(50));
    expect(h.player.seeks, [sec(4)]);
    expect(h.engine.loopIndex, 1);
    near(h, 4);
    await h.run(ms(4100));
    expect(h.engine.loopIndex, 2);
  });

  group('UT-03 只设了一个点', () {
    for (final which in ['A', 'B']) {
      test('只设 $which：一直播到视频末尾，不循环', () async {
        final h = await playing(3, duration: sec(12));
        if (which == 'A') {
          h.engine.setA(sec(3));
        } else {
          h.engine.setB(sec(5));
        }
        await h.run(sec(10));
        expect(h.player.seeks, isEmpty);
        expect(h.engine.phase, PracticePhase.finished);
        near(h, 12, within: 150);
      });
    }

    test('循环练习中清掉 A、B，再只设 A：也是播到末尾，设好 B 才又循环', () async {
      final h = Harness(config: base, duration: sec(20));
      h.engine
        ..setA(sec(2))
        ..setB(sec(4));
      await h.engine.togglePlay();
      await h.run(sec(5));
      h.engine.clearAB();
      await h.run(sec(5));
      expect(h.engine.loopIndex, 0);
      h.engine.setA(h.player.pos);
      final a = h.engine.a!;
      h.player.seeks.clear();
      await h.run(sec(2));
      expect(h.player.seeks, isEmpty);
      h.engine.setB(h.player.pos);
      await h.run(ms(100));
      expect(h.player.seeks, [a]);
      expect(h.engine.loopIndex, 1);
    });
  });

  group('UT-04 中途打开循环', () {
    test('还没到 B：播到 B 回到 A', () async {
      final h = Harness(config: base);
      h.engine
        ..setLoopEnabled(false)
        ..setA(sec(4))
        ..setB(sec(8));
      await h.engine.togglePlay();
      await h.run(sec(6));
      expect(h.player.seeks, isEmpty);
      h.engine.setLoopEnabled(true);
      await h.run(ms(1500));
      expect(h.player.seeks, isEmpty);
      await h.run(ms(600));
      expect(h.player.seeks, [sec(4)]);
      expect(h.engine.loopIndex, 1);
    });

    test('已经过了 B：马上回到 A', () async {
      final h = Harness(config: base);
      h.engine
        ..setLoopEnabled(false)
        ..setA(sec(4))
        ..setB(sec(8));
      await h.engine.togglePlay();
      await h.run(sec(12));
      h.engine.setLoopEnabled(true);
      await h.run(ms(50));
      expect(h.player.seeks, [sec(4)]);
      expect(h.engine.loopIndex, 1);
    });

    test('循环练习中关掉循环、播过了 B，再打开：遍数从头算', () async {
      final h = Harness(config: base.copyWith(repeatCount: 2));
      h.engine
        ..setA(sec(4))
        ..setB(sec(8));
      await h.engine.togglePlay();
      await h.run(sec(5)); // 第 2 遍
      expect(h.engine.loopIndex, 2);
      h.engine.setLoopEnabled(false);
      await h.run(sec(5));
      near(h, 10);
      h.loops.clear();
      h.engine.setLoopEnabled(true);
      await h.run(ms(50));
      expect(h.engine.loopIndex, 1);
      await h.run(sec(9));
      expect(h.engine.phase, PracticePhase.finished);
      expect(h.loops.map((e) => e.$2), containsAllInOrder([1, 2]));
    });

    test('循环练习中关掉又马上打开（还没到 B）：遍数接着算，和原来一样', () async {
      final h = Harness(config: base);
      h.engine
        ..setA(sec(4))
        ..setB(sec(8));
      await h.engine.togglePlay();
      await h.run(sec(5));
      h.engine.setLoopEnabled(false);
      await h.run(ms(500));
      h.engine.setLoopEnabled(true);
      await h.run(sec(3));
      expect(h.engine.loopIndex, 3);
    });
  });

  group('UT-05 暂停后设好', () {
    test('停在原处；再点播放从 A 开始，先倒计时', () async {
      final h = await playing(
        10,
        config: const PracticeConfig(countdownSeconds: 3),
      );
      await h.engine.togglePlay();
      expect(h.engine.phase, PracticePhase.paused);
      h.engine
        ..setA(sec(4))
        ..setB(sec(8));
      await h.run(ms(300));
      expect(h.player.seeks, isEmpty);
      expect(h.player.playing, isFalse);
      near(h, 10);

      await h.engine.togglePlay();
      expect(h.engine.phase, PracticePhase.countdown);
      expect(h.engine.loopIndex, 1);
      expect(h.player.pos, sec(4));
      await h.run(ms(3100));
      expect(h.engine.phase, PracticePhase.playing);
      near(h, 4.1);
      expect(h.ticks, [3, 2, 1]);
    });

    test('暂停后打开循环，也从 A 开始', () async {
      final h = Harness(config: base);
      h.engine
        ..setLoopEnabled(false)
        ..setA(sec(4))
        ..setB(sec(8));
      await h.engine.togglePlay();
      await h.run(sec(6));
      await h.engine.togglePlay();
      h.engine.setLoopEnabled(true);
      await h.engine.togglePlay();
      expect(h.player.seeks, [sec(4)]);
      expect(h.engine.loopIndex, 1);
      expect(h.engine.phase, PracticePhase.playing);
    });

    test('点了暂停、设点、播放一气呵成（动作还在排队）也一样', () async {
      final h = await playing(10);
      final p = h.engine.togglePlay();
      h.engine
        ..setA(sec(4))
        ..setB(sec(8));
      final q = h.engine.togglePlay();
      await Future.wait([p, q]);
      expect(h.player.seeks, [sec(4)]);
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.engine.loopIndex, 1);
    });

    // OPT-11 2.1 表里的②取代了原来的"从原处接着练"：暂停以后动过 A、B，再点播放回到这一遍的
    // 起点（倒计时关着，直接放），这一遍不算练完，遍数不变。
    test('循环练习中暂停、改 B、继续：从这一遍的起点开始，遍数不变（OPT-11 2.1 ②）', () async {
      final h = Harness(config: base);
      h.engine
        ..setA(sec(4))
        ..setB(sec(8));
      await h.engine.togglePlay();
      await h.run(sec(5));
      await h.engine.togglePlay();
      h.player.seeks.clear();
      h.engine.setB(sec(9));
      await h.engine.togglePlay();
      expect(h.player.seeks, [sec(4)]);
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.engine.loopIndex, 2);
    });
  });

  group('UT-06 遍数和倒计时', () {
    for (final repeat in [1, 3]) {
      for (final (name, type, trigger) in [
        ('不倒计时', CountdownType.off, CountdownTrigger.everyLoop),
        ('仅第一遍', CountdownType.seconds, CountdownTrigger.firstLoopOnly),
        ('每一遍', CountdownType.seconds, CountdownTrigger.everyLoop),
      ]) {
        test('重复 $repeat 遍，倒计时：$name', () async {
          final h = await playing(
            5,
            config: PracticeConfig(
              countdownType: type,
              countdownTrigger: trigger,
              countdownSeconds: 3,
              repeatCount: repeat,
            ),
          );
          h.engine
            ..setA(sec(4))
            ..setB(sec(6));
          await h.run(ms(900));
          expect(h.engine.loopIndex, 0);
          expect(h.ticks, isEmpty);
          await h.run(sec(30));
          expect(h.engine.phase, PracticePhase.finished);
          // 从回到 A 起完整练 repeat 遍，另外收尾停在 B。
          expect(h.player.seeks, [
            for (var i = 0; i < repeat; i++) sec(4),
            sec(6),
          ]);
          expect(h.loops.map((e) => e.$2).toList(), [
            0,
            for (var i = 1; i <= repeat; i++) i,
          ]);
          final counts = switch (name) {
            '不倒计时' => 0,
            '仅第一遍' => 1,
            _ => repeat,
          };
          expect(h.ticks, [for (var i = 0; i < counts; i++) ...const [3, 2, 1]]);
        });
      }
    }

    test('先休息再倒计时，然后从 A 开始', () async {
      final h = await playing(
        5,
        config: const PracticeConfig(countdownSeconds: 3, restSeconds: 2),
      );
      h.engine
        ..setA(sec(4))
        ..setB(sec(6));
      await h.run(ms(1100));
      expect(h.engine.phase, PracticePhase.resting);
      expect(h.player.pos, sec(4));
      await h.run(ms(2000));
      expect(h.engine.phase, PracticePhase.countdown);
      await h.run(ms(3000));
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.engine.loopIndex, 1);
    });
  });

  group('UT-07 渐进加速、分解练习', () {
    test('转换的半遍保持当前速度，回到 A 从第一档开始', () async {
      final h = await playing(
        5,
        config: base.copyWith(
          trainerEnabled: true,
          trainerStart: 0.6,
          trainerTarget: 1.0,
          trainerStep: 0.1,
          trainerEveryLoops: 2,
        ),
      );
      h.engine
        ..setA(sec(4))
        ..setB(sec(7));
      await h.run(ms(1900));
      expect(h.player.speed, 1.0);
      await h.run(ms(200));
      expect(h.player.seeks, [sec(4)]);
      expect(h.player.speed, 0.6);
      await h.run(sec(5)); // 第 2 遍还是第一档
      expect(h.engine.loopIndex, 2);
      expect(h.player.speed, 0.6);
      await h.run(sec(5));
      expect(h.engine.loopIndex, 3);
      expect(h.player.speed, 0.7);
    });

    Future<Harness> drill(num until) async {
      final h = Harness(
        config: base.copyWith(drillMode: DrillMode.each, repeatCount: 2),
      );
      h.engine.setGrid(grid120);
      await h.engine.togglePlay();
      await h.run(sec(until));
      h.player.seeks.clear();
      h.loops.clear();
      h.engine
        ..setA(sec(4))
        ..setB(sec(12));
      return h;
    }

    test('还在第 1 步里：播到第 1 步的终点，回到第 1 步开头', () async {
      final h = await drill(6);
      await h.run(ms(1900));
      expect(h.player.seeks, isEmpty);
      await h.run(ms(200));
      expect(h.player.seeks, [sec(4)]);
      expect((h.engine.drillStepIndex, h.engine.loopIndex), (0, 1));
      await h.run(sec(33));
      // 第 1 步、第 2 步、整段各练满 2 遍。
      expect(h.loops, [
        (0, 0),
        (0, 1),
        (0, 2),
        (1, 1),
        (1, 2),
        (2, 1),
        (2, 2),
      ]);
      expect(h.engine.phase, PracticePhase.finished);
    });

    test('已经过了第 1 步的终点：马上回到第 1 步开头', () async {
      final h = await drill(10);
      await h.run(ms(50));
      expect(h.player.seeks, [sec(4)]);
      expect((h.engine.drillStepIndex, h.engine.loopIndex), (0, 1));
    });
  });

  group('UT-08 跟拍、结束动作"继续播放"不会自己变成循环', () {
    test('playFree：有 A、B 也一直往后播，用户动了 B 才变', () async {
      final h = Harness(config: base);
      h.engine
        ..setA(sec(4))
        ..setB(sec(8));
      await h.engine.playFree();
      await h.run(sec(15));
      expect(h.player.seeks, isEmpty);
      near(h, 15);
      h.engine.setB(sec(12));
      await h.run(ms(50));
      expect(h.player.seeks, [sec(4)]);
    });

    test('"继续播放"：练完接着往后播，重新开循环才变，再练满', () async {
      final h = Harness(
        config: base.copyWith(
          repeatCount: 2,
          endAction: EndAction.continuePlaying,
        ),
      );
      h.engine
        ..setA(sec(4))
        ..setB(sec(6));
      await h.engine.togglePlay();
      await h.run(sec(10));
      expect(h.player.seeks, [sec(4), sec(4)]);
      near(h, 12);
      h.loops.clear();

      h.engine.setLoopEnabled(false);
      await h.run(sec(1));
      h.engine.setLoopEnabled(true);
      await h.run(sec(8));
      expect(h.player.seeks, [sec(4), sec(4), sec(4), sec(4)]);
      expect(h.loops.map((e) => e.$2), containsAllInOrder([1, 2]));
      near(h, 10); // 练满 2 遍后又从 B（6 秒）往后播了 4 秒
    });

    test('改别的设置（速度、重复次数）不会变成循环', () async {
      final h = Harness(config: base);
      h.engine
        ..setA(sec(4))
        ..setB(sec(8));
      await h.engine.playFree();
      await h.run(sec(9));
      await h.engine.setSpeed(0.5);
      await h.engine.updateConfig(h.engine.config.copyWith(repeatCount: 5));
      h.engine.setGrid(grid120);
      await h.run(sec(2));
      expect(h.player.seeks, isEmpty);
    });
  });

  group('UT-09 setRange', () {
    PracticeEngine engine() => Harness(config: base).engine
      ..setA(sec(10))
      ..setB(sec(14));

    test('整段往后、往前换：不交换、不压缩，只通知一次', () {
      final e = engine();
      var n = 0;
      e.addListener(() => n++);
      e.setRange(sec(20), sec(24));
      expect((e.a, e.b), (sec(20), sec(24)));
      expect(n, 1);
      e.setRange(sec(2), sec(6));
      expect((e.a, e.b), (sec(2), sec(6)));
    });

    test('合法的值原样存下，不取整：FEAT-07 靠它认出现在是第几个八拍', () {
      const a = Duration(microseconds: 20123457);
      const b = Duration(microseconds: 24123461);
      final e = engine()..setRange(a, b);
      expect((e.a, e.b), (a, b));
    });

    test('反着传：换过来', () {
      final e = engine()..setRange(sec(24), sec(20));
      expect((e.a, e.b), (sec(20), sec(24)));
    });

    test('太短：拉到最短长度；在视频末尾就把 A 往前挪', () {
      final e = engine()..setRange(sec(20), ms(20100));
      expect((e.a, e.b), (sec(20), sec(20) + kMinSegment));
      e.setRange(ms(119900), sec(120));
      expect((e.a, e.b), (sec(120) - kMinSegment, sec(120)));
    });

    test('超出视频：收到视频范围里', () {
      final e = engine()..setRange(sec(-3), sec(300));
      expect((e.a, e.b), (Duration.zero, sec(120)));
    });

    test('只留一个点、两个都去掉', () {
      final e = engine()..setRange(sec(20), null);
      expect((e.a, e.b), (sec(20), null));
      e.setRange(null, sec(8));
      expect((e.a, e.b), (null, sec(8)));
      e.setRange(null, null);
      expect((e.a, e.b), (null, null));
    });

    test('自由播放中一次设好两点：转成循环', () async {
      final h = await playing(5);
      h.engine.setRange(sec(4), sec(6));
      await h.run(ms(1100));
      expect(h.player.seeks, [sec(4)]);
      expect(h.engine.loopIndex, 1);
    });

    test('循环练习中整段换到前面、后面：到新的 B（或已经过了）就回到新的 A', () async {
      final h = Harness(config: base);
      h.engine
        ..setA(sec(10))
        ..setB(sec(14));
      await h.engine.togglePlay();
      await h.run(sec(1));
      h.engine.setRange(sec(4), sec(8));
      await h.run(ms(50));
      expect(h.player.seeks, [sec(10), sec(4)]);
      h.engine.setRange(sec(20), sec(24));
      await h.engine.seek(sec(23));
      await h.run(ms(1100));
      expect(h.player.seeks.last, sec(20));
    });

    test('循环练习中去掉 B 只留 A：接着往后播到末尾，补上 B 从头算遍数', () async {
      final h = Harness(config: base, duration: sec(20));
      h.engine
        ..setA(sec(2))
        ..setB(sec(4));
      await h.engine.togglePlay();
      await h.run(sec(5));
      expect(h.engine.loopIndex, 3);
      h.engine.setRange(sec(4), null);
      h.player.seeks.clear();
      await h.run(sec(3));
      expect(h.player.seeks, isEmpty);
      expect(h.engine.loopIndex, 0);
      h.engine.setB(sec(7));
      await h.run(sec(2));
      expect(h.player.seeks, [sec(4)]);
      expect(h.engine.loopIndex, 1);
    });
  });

  group('UT-10 节拍器', () {
    /// 从 [from] 起 [len] 这么久里听到的字（时刻从 [from] 算起）。
    List<(Duration, int)> after(o3.Sim s, Duration from, Duration len) => [
      for (final (t, n) in s.heard)
        if (t >= from - ms(100) && t < from + len) (t - from, n),
    ];

    test('转换后第一次回到 A：和已有的循环一样，"一"只念一次、B 点那拍不重复念、不晚', () {
      late List<(Duration, int)> converted, normal;
      fakeAsync((async) {
        // 自由播放到 9 秒，设 A=8、B=12（"一"在 8、12 秒）。
        final s = o3.Sim(async);
        s.engine.togglePlay();
        s.run(sec(9));
        s.engine
          ..setA(sec(8))
          ..setB(sec(12));
        s.run(ms(12200));
        expect(s.player.seekCalls.map((e) => e.$2), everyElement(sec(8)));
        final jump = s.player.seekCalls.first.$1;
        expect((jump - sec(12)).inMilliseconds.abs(), lessThan(40));
        converted = after(s, jump, sec(7));
        for (final (n, off) in s.offsets()) {
          expect(off.abs(), lessThanOrEqualTo(15), reason: '"$n" 偏了 ${off}ms');
        }
      });
      fakeAsync((async) {
        final s = o3.Sim(async);
        s.engine
          ..setA(sec(8))
          ..setB(sec(12));
        s.engine.togglePlay();
        s.run(sec(12));
        // 第 0 次是起播前跳到 A。
        final jump = s.player.seekCalls[1].$1;
        normal = after(s, jump, sec(7));
      });
      expect(converted.map((e) => e.$2), normal.map((e) => e.$2));
      expect(converted.where((e) => e.$2 == 1).length, 2);
      for (var i = 0; i < normal.length; i++) {
        expect(
          (converted[i].$1 - normal[i].$1).inMilliseconds.abs(),
          lessThanOrEqualTo(12),
        );
      }
    });

    test('有跳回延迟时也提前发跳转命令，A 点第一拍不晚', () {
      fakeAsync((async) {
        final s = o3.Sim(async);
        s.engine.startLatency = (_) => ms(100);
        s.player
          ..latency = ms(100)
          ..seekLatency = ms(100);
        s.engine.togglePlay();
        s.run(sec(9));
        s.engine
          ..setA(sec(8))
          ..setB(sec(12));
        final before = s.player.pos;
        s.run(sec(6));
        final (at, to) = s.player.seekCalls.first;
        expect(to, sec(8));
        // 视频本该到 B 的时刻往前 100 毫秒。
        expect(
          (at - (sec(9) + sec(12) - before - ms(100))).inMilliseconds.abs(),
          lessThanOrEqualTo(12),
        );
        for (final (n, off) in s.offsets()) {
          expect(off.abs(), lessThanOrEqualTo(15), reason: '"$n" 偏了 ${off}ms');
        }
      });
    });

    test('过了 B 才转换：马上跳回，"一"只念一次', () {
      fakeAsync((async) {
        final s = o3.Sim(async);
        s.engine.togglePlay();
        s.run(ms(13200));
        s.heard.clear();
        s.engine
          ..setA(sec(8))
          ..setB(sec(12));
        s.run(ms(3800));
        expect(s.player.seekCalls.map((e) => e.$2), [sec(8)]);
        expect(s.countOnes(), 1, reason: '${s.heard}');
        expect(s.heard.map((e) => e.$2), [1, 2, 3, 4, 5, 6, 7, 8]);
      });
    });
  });
}
