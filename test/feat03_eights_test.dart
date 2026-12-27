import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/eights.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/store.dart';
import 'package:flutter_test/flutter_test.dart';

/// FEAT-03 按八拍练习：纯函数（AC-9，UT-01～07）和练习引擎的分解练习流程（AC-4、AC-5、AC-8）。

Duration ms(int v) => Duration(milliseconds: v);
Duration sec(num v) => Duration(microseconds: (v * 1e6).round());

class FakePlayer implements PlayerPort {
  FakePlayer(this.duration);

  @override
  final Duration duration;

  Duration pos = Duration.zero;
  bool playing = false;
  double speed = 1.0;
  final List<Duration> seeks = [];

  void advance(Duration wall) {
    if (!playing) return;
    pos += Duration(microseconds: (wall.inMicroseconds * speed).round());
    if (pos > duration) {
      pos = duration;
      playing = false;
    }
  }

  @override
  Future<Duration> position() async => pos;

  @override
  Future<void> play() async => playing = true;

  @override
  Future<void> pause() async => playing = false;

  @override
  Future<void> seekTo(Duration position) async {
    pos = position;
    seeks.add(position);
  }

  @override
  Future<void> setSpeed(double s) async => speed = s;
}

class Harness {
  Harness({
    PracticeConfig config = const PracticeConfig(),
    Duration duration = const Duration(seconds: 120),
  }) : player = FakePlayer(duration) {
    engine = PracticeEngine(
      player,
      config: config,
      onCountTick: ticks.add,
      clock: () => now,
    );
    engine.onNotice = notices.add;
    engine.addListener(_record);
  }

  final FakePlayer player;
  late final PracticeEngine engine;
  final List<int> ticks = [];
  final List<String> notices = [];
  Duration now = Duration.zero;

  /// 每一遍开始时记下（第几步、第几遍）。
  final List<(int, int)> loops = [];
  Duration? playedAt;

  void _record() {
    if (engine.phase == PracticePhase.playing) {
      playedAt ??= now;
      final e = (engine.drillStepIndex, engine.loopIndex);
      if (loops.isEmpty || loops.last != e) loops.add(e);
    }
  }

  Future<void> run(Duration wall) async {
    const frame = Duration(milliseconds: 10);
    var left = wall;
    while (left > Duration.zero) {
      final step = left < frame ? left : frame;
      player.advance(step);
      now += step;
      await engine.tick(now);
      left -= step;
    }
  }
}

/// 120 BPM：一拍 0.5 秒，一个八拍 4 秒；起拍点在 0。
const grid120 = BeatGrid(bpm: 120);

void main() {
  // ------------------------------------------------------------ UT-01 切分

  group('UT-01 按八拍切分', () {
    test('整数个八拍', () {
      final e = splitEights(grid120, sec(4), sec(20));
      expect(e, [
        EightRange(sec(4), sec(8)),
        EightRange(sec(8), sec(12)),
        EightRange(sec(12), sec(16)),
        EightRange(sec(16), sec(20)),
      ]);
    });

    test('毫秒误差不会多出一个很短的组', () {
      expect(splitEights(grid120, sec(4), sec(12.004)).length, 2);
      expect(splitEights(grid120, sec(4), sec(11.996)).length, 2);
      expect(splitEights(grid120, sec(4), sec(11.996)).last.end, sec(11.996));
    });

    test('不是整数：最后一组按实际长度', () {
      // 3.5 个八拍
      final e = splitEights(grid120, sec(4), sec(18));
      expect(e.length, 4);
      expect(e.last, EightRange(sec(16), sec(18)));
    });

    test('不到一组：空', () {
      expect(splitEights(grid120, sec(4), sec(7)), isEmpty);
      expect(splitEights(grid120, sec(4), sec(4)), isEmpty);
      // 差不到半拍算一组
      expect(splitEights(grid120, sec(4), sec(7.8)).length, 1);
    });

    test('四拍一组', () {
      final g = grid120.copyWith(beatsPerBar: 4);
      expect(splitEights(g, sec(4), sec(12)).length, 4);
    });
  });

  // ------------------------------------------------------------ UT-02 步骤

  group('UT-02 分解练习步骤', () {
    test('逐个八拍：每组一次，最后整段', () {
      expect(drillSteps(4, DrillMode.each), const [
        DrillStep(0, 0),
        DrillStep(1, 1),
        DrillStep(2, 2),
        DrillStep(3, 3),
        DrillStep(0, 3),
      ]);
      expect(drillSteps(1, DrillMode.each), const [DrillStep(0, 0)]);
    });

    test('累加：1、12、123、1234', () {
      expect(drillSteps(4, DrillMode.build), const [
        DrillStep(0, 0),
        DrillStep(0, 1),
        DrillStep(0, 2),
        DrillStep(0, 3),
      ]);
    });

    test('关、没有组：没有步骤', () {
      expect(drillSteps(4, DrillMode.off), isEmpty);
      expect(drillSteps(0, DrillMode.build), isEmpty);
    });

    test('进度文字', () {
      expect(drillStepLabel(const DrillStep(0, 1), 8), '1～2 八拍');
      expect(drillStepLabel(const DrillStep(2, 2), 8), '第 3 个八拍');
      expect(drillStepLabel(const DrillStep(0, 3), 4), '1～4 四拍');
    });
  });

  // ------------------------------------------------------------ UT-03 吸附

  group('UT-03 吸附', () {
    const dur = Duration(seconds: 60);

    test('最近的"1"', () {
      final r = snapPoint(grid120, sec(9.7), SnapMode.one, dur)!;
      expect(r.time, sec(8));
      expect(r.beat.bar, 3);
      expect(snapMessage(r, grid120), '已对齐到第 3 个八拍');
      expect(snapPoint(grid120, sec(10.1), SnapMode.one, dur)!.time, sec(12));
    });

    test('最近的拍子', () {
      final r = snapPoint(grid120, sec(9.7), SnapMode.beat, dur)!;
      expect(r.time, sec(9.5));
      expect(r.beat.number, 4);
      expect(snapMessage(r, grid120), '已对齐到第 3 个八拍的第 4 拍');
    });

    test('不吸附', () {
      expect(snapPoint(grid120, sec(9.7), SnapMode.off, dur), isNull);
    });

    test('起拍点之前', () {
      const g = BeatGrid(bpm: 120, downbeat: Duration(seconds: 9));
      final r = snapPoint(g, sec(4.6), SnapMode.one, dur)!;
      expect(r.time, sec(5));
      expect(r.beat.bar, 0);
      expect(snapMessage(r, g), '已对齐到"1"');
    });

    test('视频开头、结尾：最近的超出范围时用另一边的', () {
      const g = BeatGrid(bpm: 120, downbeat: Duration(milliseconds: 3000));
      // 最近的"1"在 −1 秒，改用 3 秒
      expect(snapPoint(g, sec(0.2), SnapMode.one, dur)!.time, sec(3));
      // 结尾：最近的"1"在 59 秒之后的 63 秒超出，改用 59 秒
      expect(snapPoint(g, sec(61.5), SnapMode.one, sec(62))!.time, sec(59));
    });

    test('之后的第一个对齐点（BUG-06 2.2）：正好在点上算这一个，超出视频末尾就没有', () {
      Duration? next(
        double from,
        SnapMode mode, {
        BeatGrid grid = grid120,
        double duration = 60,
      }) => nextSnapPoint(grid, sec(from), mode, sec(duration))?.time;

      expect(next(4.5, SnapMode.one), sec(8));
      expect(next(8, SnapMode.one), sec(8));
      expect(next(8.001, SnapMode.one), sec(12));
      expect(next(4.6, SnapMode.beat), sec(5));
      expect(next(4.5, SnapMode.beat), sec(4.5));
      // 四拍一组的网格，"1"就是半个八拍。
      const four = BeatGrid(bpm: 120, beatsPerBar: 4);
      expect(next(4.5, SnapMode.one, grid: four), sec(6));
      // 视频末尾。
      expect(next(8.5, SnapMode.one, duration: 12), sec(12));
      expect(next(8.5, SnapMode.one, duration: 11.9), isNull);
      expect(next(11.8, SnapMode.beat, duration: 11.9), isNull);
      expect(next(4.5, SnapMode.off), isNull);

      // 一拍的长度不是整毫秒：从对齐点自己找，找到的还是它，不会被舍入误差推到下一个。
      const g = BeatGrid(bpm: 128.3, downbeat: Duration(milliseconds: 1234));
      for (var i = 1; i < 300; i++) {
        expect(
          nextSnapPoint(g, g.beatTime(i), SnapMode.beat, sec(600))!.beat.index,
          i,
        );
      }
    });
  });

  // ------------------------------------------------------------ UT-04 按拍移动

  group('UT-04 按拍移动', () {
    const dur = Duration(seconds: 60);
    test('±1 拍、±1 个八拍', () {
      expect(shiftByBeats(grid120, sec(8), 1, dur), sec(8.5));
      expect(shiftByBeats(grid120, sec(8), -1, dur), sec(7.5));
      expect(shiftByBeats(grid120, sec(8), 8, dur), sec(12));
      expect(
        shiftByBeats(grid120.copyWith(beatsPerBar: 4), sec(8), -4, dur),
        sec(6),
      );
    });
    test('不超出视频范围', () {
      expect(shiftByBeats(grid120, sec(2), -8, dur), Duration.zero);
      expect(shiftByBeats(grid120, sec(58), 8, dur), dur);
    });
  });

  // ------------------------------------------------------------ UT-05 倒计时

  group('UT-05 倒计时起拍', () {
    test('念的数：4 拍"五六七八"，8 拍"一……八"', () {
      expect(countdownNumbers(4), [5, 6, 7, 8]);
      expect(countdownNumbers(8), [1, 2, 3, 4, 5, 6, 7, 8]);
    });

    test('起点在拍子上：倒计时就是起点往前 N 拍', () {
      final o = countdownOffsets(grid120, sec(8), 4, 1.0);
      expect(o, [ms(-2000), ms(-1500), ms(-1000), ms(-500)]);
      // 半速：一拍 1 秒
      expect(countdownOffsets(grid120, sec(8), 4, 0.5).first, ms(-4000));
    });

    test('起点不在拍子上：最后一下之后正好一拍是起点后的第一拍', () {
      expect(gapToFirstBeat(grid120, sec(10.2)), ms(300));
      expect(gapToFirstBeat(grid120, sec(10.5)), Duration.zero);
      final o = countdownOffsets(grid120, sec(10.2), 4, 1.0);
      // 第一拍在播放后 300ms，最后一下在它前一拍
      expect(o.last, ms(300 - 500));
    });
  });

  // UT-06 敲屏幕校准已由 OPT-04 的"听两声对齐"代替，见 test/opt04_calibrate_countdown_test.dart。

  // ------------------------------------------------------------ UT-07 刻度

  group('UT-07 刻度省略', () {
    test('一拍不到 6 像素只画"1"，"1"也太密时隔组画', () {
      expect(tickPlan(10, 8), (allBeats: true, barStride: 1));
      expect(tickPlan(5, 8), (allBeats: false, barStride: 1));
      expect(tickPlan(0.5, 8), (allBeats: false, barStride: 2));
      expect(tickPlan(0.2, 8), (allBeats: false, barStride: 4));
    });
  });

  // ------------------------------------------------------------ 引擎

  group('分解练习（AC-5）', () {
    const base = PracticeConfig(
      countdownType: CountdownType.off,
      repeatCount: 2,
    );

    Harness drill(DrillMode mode, {PracticeConfig config = base}) {
      final h = Harness(config: config.copyWith(drillMode: mode));
      h.engine
        ..setGrid(grid120)
        ..setA(sec(4))
        ..setB(sec(20));
      return h;
    }

    test('逐个八拍：1、1、2、2、3、3、4、4，再整段 2 遍，最后提示练完', () async {
      final h = drill(DrillMode.each);
      expect(h.engine.drillPlan.length, 5);
      await h.engine.togglePlay();
      await h.run(const Duration(seconds: 70));
      expect(h.loops, [
        (0, 1),
        (0, 2),
        (1, 1),
        (1, 2),
        (2, 1),
        (2, 2),
        (3, 1),
        (3, 2),
        (4, 1),
        (4, 2),
      ]);
      expect(h.engine.phase, PracticePhase.finished);
      expect(h.notices, ['这段练完了']);
      // 每一步从它自己的开头播
      expect(
        h.player.seeks,
        containsAllInOrder([sec(4), sec(8), sec(12), sec(16), sec(4)]),
      );
    });

    test('累加：1×2、12×2、123×2、1234×2', () async {
      final h = drill(DrillMode.build);
      await h.engine.togglePlay();
      expect(h.engine.drillRange, EightRange(sec(4), sec(8)));
      await h.run(const Duration(seconds: 85));
      expect(h.loops, [
        (0, 1),
        (0, 2),
        (1, 1),
        (1, 2),
        (2, 1),
        (2, 2),
        (3, 1),
        (3, 2),
      ]);
      expect(h.engine.phase, PracticePhase.finished);
    });

    test('休息和倒计时在每一遍之间都有；渐进加速每步重新开始', () async {
      final h = drill(
        DrillMode.build,
        config: base.copyWith(
          restSeconds: 1,
          countdownType: CountdownType.seconds,
          countdownSeconds: 3,
          trainerEnabled: true,
          trainerStart: 0.5,
          trainerTarget: 1.0,
          trainerStep: 0.5,
          trainerEveryLoops: 1,
        ),
      );
      final speeds = <(int, int, double)>[];
      h.engine.addListener(() {
        if (h.engine.phase == PracticePhase.playing) {
          final e = (
            h.engine.drillStepIndex,
            h.engine.loopIndex,
            h.engine.currentSpeed,
          );
          if (speeds.isEmpty || speeds.last != e) speeds.add(e);
        }
      });
      await h.engine.togglePlay();
      expect(h.engine.phase, PracticePhase.countdown);
      var rests = 0;
      var countdowns = 0;
      var last = h.engine.phase;
      h.engine.addListener(() {
        final p = h.engine.phase;
        if (p != last) {
          if (p == PracticePhase.resting) rests++;
          if (p == PracticePhase.countdown) countdowns++;
          last = p;
        }
      });
      await h.run(const Duration(seconds: 80));
      expect(speeds.take(4).toList(), [
        (0, 1, 0.5),
        (0, 2, 1.0),
        (1, 1, 0.5),
        (1, 2, 1.0),
      ]);
      // 第一遍之后的 7 次换遍都先休息再倒计时
      expect(rests, greaterThanOrEqualTo(5));
      expect(countdowns, rests);
    });

    test('上一步 / 下一步', () async {
      final h = drill(DrillMode.each);
      await h.engine.togglePlay();
      await h.engine.jumpStep(1);
      expect(h.engine.drillStepIndex, 1);
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.player.pos, sec(8));
      await h.engine.jumpStep(-1);
      expect(h.engine.drillStepIndex, 0);
      expect(h.player.pos, sec(4));
      await h.engine.jumpStep(-1);
      expect(h.engine.drillStepIndex, 0);
      // 没在练：只移到那一步开头
      await h.engine.stop();
      await h.engine.jumpStep(1);
      expect(h.engine.phase, PracticePhase.idle);
      expect(h.player.pos, sec(8));
    });

    test('重复无限：每步练 3 遍停下等"下一步"', () async {
      final h = drill(DrillMode.each, config: base.copyWith(repeatCount: 0));
      await h.engine.togglePlay();
      await h.run(const Duration(seconds: 13));
      expect(h.loops, [(0, 1), (0, 2), (0, 3)]);
      expect(h.engine.waitingNextStep, isTrue);
      expect(h.engine.phase, PracticePhase.idle);
      expect(h.notices.single, contains('下一步'));
      await h.engine.jumpStep(1);
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.engine.drillStepIndex, 1);
    });

    test('切后台（停下）回来从当前这一步开头继续；练完再播从第一步开始', () async {
      final h = drill(DrillMode.each);
      await h.engine.togglePlay();
      await h.run(const Duration(seconds: 17)); // 进入第 3 步
      expect(h.engine.drillStepIndex, 2);
      await h.engine.stop();
      await h.engine.togglePlay();
      expect(h.engine.drillStepIndex, 2);
      expect(h.engine.loopIndex, 1);
      expect(h.player.pos, sec(12));
      await h.run(const Duration(seconds: 60));
      expect(h.engine.phase, PracticePhase.finished);
      await h.engine.togglePlay();
      expect(h.engine.drillStepIndex, 0);
    });

    test('练习中改了网格：停下回到第一步，提示', () async {
      final h = drill(DrillMode.each);
      await h.engine.togglePlay();
      await h.run(const Duration(seconds: 9));
      expect(h.engine.drillStepIndex, 1);
      h.engine.setGrid(grid120.withBpm(121));
      await h.run(const Duration(milliseconds: 20));
      expect(h.engine.phase, PracticePhase.idle);
      expect(h.engine.drillStepIndex, 0);
      expect(h.notices, ['节拍改了，从头开始']);
    });

    test('段落不到一个八拍：分解练习不生效，按原来整段循环', () async {
      final h = Harness(config: base.copyWith(drillMode: DrillMode.each));
      h.engine
        ..setGrid(grid120)
        ..setA(sec(4))
        ..setB(sec(6));
      expect(h.engine.drilling, isFalse);
      await h.engine.togglePlay();
      await h.run(const Duration(milliseconds: 4500));
      expect(h.engine.phase, PracticePhase.finished);
      expect(h.engine.loopIndex, 2);
    });

    test('AC-8：分解练习关时和原来一样', () async {
      final h = drill(DrillMode.off);
      await h.engine.togglePlay();
      expect(h.engine.drillRange, isNull);
      await h.run(const Duration(seconds: 33));
      expect(h.engine.loopIndex, 2);
      expect(h.engine.phase, PracticePhase.finished);
      expect(h.player.pos, sec(20));
      expect(h.notices, ['这段练完了']); // v0.4.0 起也说（BUG-06 2.5）
    });
  });

  group('倒计时起拍（AC-4）', () {
    test('起点不在拍子上：最后一下之后正好一拍是起点后的第一拍；念的是那一拍之前的真实拍号（OPT-04）', () async {
      final h = Harness(
        config: const PracticeConfig(
          countdownType: CountdownType.beats,
          countdownBeats: 4,
        ),
      );
      h.engine
        ..setGrid(grid120)
        ..setA(sec(10.2))
        ..setB(sec(20));
      final numbers = <int>[];
      h.engine.addListener(() {
        final n = h.engine.countdownNumber;
        if (n != null && (numbers.isEmpty || numbers.last != n)) numbers.add(n);
      });
      await h.engine.togglePlay();
      expect(h.engine.countdownByBeats, isTrue);
      final times = h.engine.countdownTimes;
      expect(times, [ms(0), ms(500), ms(1000), ms(1500)]);
      expect(h.engine.countdownPlayAt, ms(1700));
      await h.run(const Duration(seconds: 3));
      // 第一拍 10.5 秒是"六"，倒计时念它前面的"二三四五"（OPT-04 3.3，原来念"五六七八"）。
      expect(numbers, [2, 3, 4, 5]);
      // 帧是 10ms，开始播放的时刻落在 1700ms 之后的第一帧
      expect(h.playedAt!.inMilliseconds, inInclusiveRange(1700, 1710));
      // 第一拍（10.5 秒）在最后一下之后一拍
      final firstBeatAt = h.playedAt! + ms(300);
      expect(
        (firstBeatAt - times.last).inMilliseconds,
        inInclusiveRange(500, 510),
      );
    });

    test('起点在拍子上：和原来一样，倒计时满 N 拍后开始', () async {
      final h = Harness(
        config: const PracticeConfig(
          countdownType: CountdownType.beats,
          countdownBeats: 8,
        ),
      );
      h.engine
        ..setGrid(grid120)
        ..setA(sec(8))
        ..setB(sec(20));
      await h.engine.togglePlay();
      expect(h.engine.countdownPlayAt, ms(4000));
      expect(h.engine.countdownNumber, 1);
    });

    test('OPT-04 UT-01：A 在"三"上念"七八一二"；有提前进入时接起播点后的第一拍', () async {
      Future<List<int>> numbersFor(Duration a, double leadIn) async {
        final h = Harness(
          config: PracticeConfig(
            countdownType: CountdownType.beats,
            countdownBeats: 4,
            leadInSeconds: leadIn,
          ),
        );
        h.engine
          ..setGrid(grid120)
          ..setA(a)
          ..setB(sec(20));
        final seen = <int>[];
        h.engine.addListener(() {
          final n = h.engine.countdownNumber;
          if (n != null && (seen.isEmpty || seen.last != n)) seen.add(n);
        });
        await h.engine.togglePlay();
        expect(h.engine.countdownNumberList.length, 4);
        final list = h.engine.countdownNumberList;
        await h.run(const Duration(seconds: 3));
        // 大数字（countdownNumber）依次显示的就是念的数（AC-6）。
        expect(seen, list);
        return list;
      }

      // 8 秒是"一"，9 秒是"三"。
      expect(await numbersFor(sec(9), 0), [7, 8, 1, 2]);
      expect(await numbersFor(sec(8), 0), [5, 6, 7, 8]);
      // 提前进入 1 秒（两拍）：从 8 秒的"一"开始播，倒计时接"一"。
      expect(await numbersFor(sec(9), 1), [5, 6, 7, 8]);
    });
  });

  group('AC-7 保存', () {
    test('对齐方式、分解练习模式随练习设置按视频保存；旧数据用默认', () {
      const c = PracticeConfig(
        snapMode: SnapMode.beat,
        drillMode: DrillMode.build,
      );
      final state = PracticeState.fromJson(
        PracticeState(a: sec(4), b: sec(20), config: c).toJson(),
      );
      expect(state.config.snapMode, SnapMode.beat);
      expect(state.config.drillMode, DrillMode.build);
      final old = PracticeConfig.fromJson({'speed': 1.0});
      expect(old.snapMode, SnapMode.one);
      expect(old.drillMode, DrillMode.off);
    });

    test('校准结果写进当前发声方式的声音提前量（全局设置）', () {
      const s = MetronomeSettings(soundLeadMs: 20);
      final back = MetronomeSettings.fromJson(
        s.withLeadFor('pool', 80).toJson(),
      );
      expect(back.leadMsFor('pool'), 80);
      expect(back.leadMsFor('track'), 20);
    });
  });

  test('吸附到的"1"上，当前拍就是"1"（舍入误差不会算成上一组的 8）', () {
    const g = BeatGrid(bpm: 128.3, downbeat: Duration(milliseconds: 1234));
    for (var bar = 1; bar < 60; bar++) {
      final r = snapPoint(
        g,
        g.beatTime(bar * 8) + ms(30),
        SnapMode.one,
        sec(600),
      )!;
      expect(g.at(r.time).number, 1, reason: '第 $bar 组');
    }
  });
}
