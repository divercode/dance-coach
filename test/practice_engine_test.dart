import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:flutter_test/flutter_test.dart';

/// 假播放器：位置由测试按"经过的时间 × 速度"推进。
class FakePlayer implements PlayerPort {
  FakePlayer({this.duration = const Duration(seconds: 60)});

  @override
  final Duration duration;

  Duration pos = Duration.zero;
  bool playing = false;
  double speed = 1.0;
  int playCalls = 0;
  final List<Duration> seeks = [];
  final List<double> speeds = [];
  int positionCalls = 0;

  void advance(Duration wall) {
    if (!playing) return;
    pos += Duration(microseconds: (wall.inMicroseconds * speed).round());
    if (pos > duration) {
      pos = duration;
      playing = false;
    }
  }

  @override
  Future<Duration> position() async {
    positionCalls++;
    return pos;
  }

  @override
  Future<void> play() async {
    playing = true;
    playCalls++;
  }

  @override
  Future<void> pause() async => playing = false;

  @override
  Future<void> seekTo(Duration position) async {
    pos = position;
    seeks.add(position);
  }

  @override
  Future<void> setSpeed(double s) async {
    speed = s;
    speeds.add(s);
  }
}

class Harness {
  Harness({PracticeConfig config = const PracticeConfig()})
    : player = FakePlayer() {
    engine = PracticeEngine(player, config: config, onCountTick: ticks.add);
  }

  final FakePlayer player;
  late final PracticeEngine engine;
  final List<int> ticks = [];
  Duration now = Duration.zero;

  /// 以 10 毫秒为一帧推进 [wall] 这么长的真实时间。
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

const noCountdown = PracticeConfig(countdownType: CountdownType.off);

void main() {
  group('AB 循环', () {
    test('重复指定次数后停在 B 点', () async {
      final h = Harness(config: noCountdown.copyWith(repeatCount: 3));
      h.engine
        ..setA(const Duration(seconds: 10))
        ..setB(const Duration(seconds: 12));

      await h.engine.togglePlay();
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.player.pos, const Duration(seconds: 10));
      expect(h.engine.loopIndex, 1);

      await h.run(const Duration(milliseconds: 2100));
      expect(h.engine.loopIndex, 2);
      await h.run(const Duration(milliseconds: 2100));
      expect(h.engine.loopIndex, 3);
      await h.run(const Duration(milliseconds: 2100));

      expect(h.engine.phase, PracticePhase.finished);
      expect(h.player.playing, isFalse);
      expect(h.player.pos, const Duration(seconds: 12));
      expect(h.engine.loopIndex, 3);
    });

    test('无限循环不会自己停', () async {
      final h = Harness(config: noCountdown);
      h.engine
        ..setA(const Duration(seconds: 1))
        ..setB(const Duration(seconds: 2));
      await h.engine.togglePlay();
      await h.run(const Duration(seconds: 20));
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.engine.loopIndex, greaterThan(15));
      expect(h.player.pos, lessThan(const Duration(milliseconds: 2100)));
    });

    test('完成后回到 A 点', () async {
      final h = Harness(
        config: noCountdown.copyWith(
          repeatCount: 1,
          endAction: EndAction.backToA,
        ),
      );
      h.engine
        ..setA(const Duration(seconds: 5))
        ..setB(const Duration(seconds: 6));
      await h.engine.togglePlay();
      await h.run(const Duration(milliseconds: 1200));
      expect(h.engine.phase, PracticePhase.finished);
      expect(h.player.pos, const Duration(seconds: 5));
    });

    test('完成后继续往后播', () async {
      final h = Harness(
        config: noCountdown.copyWith(
          repeatCount: 1,
          endAction: EndAction.continuePlaying,
        ),
      );
      h.engine
        ..setA(const Duration(seconds: 5))
        ..setB(const Duration(seconds: 6));
      await h.engine.togglePlay();
      await h.run(const Duration(seconds: 3));
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.player.playing, isTrue);
      expect(h.player.pos, greaterThan(const Duration(seconds: 7)));
    });

    test('提前进入：从 A 点之前开始播', () async {
      final h = Harness(config: noCountdown.copyWith(leadInSeconds: 2));
      h.engine
        ..setA(const Duration(seconds: 10))
        ..setB(const Duration(seconds: 12));
      await h.engine.togglePlay();
      expect(h.player.pos, const Duration(seconds: 8));
    });

    test('每遍之间休息', () async {
      final h = Harness(config: noCountdown.copyWith(restSeconds: 3));
      h.engine
        ..setA(const Duration(seconds: 10))
        ..setB(const Duration(seconds: 11));
      await h.engine.togglePlay();
      await h.run(const Duration(milliseconds: 1050));

      expect(h.engine.phase, PracticePhase.resting);
      expect(h.player.playing, isFalse);
      expect(h.player.pos, const Duration(seconds: 10));
      expect(h.engine.restRemaining, 3);

      await h.run(const Duration(milliseconds: 2000));
      expect(h.engine.phase, PracticePhase.resting);
      await h.run(const Duration(milliseconds: 1100));
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.engine.loopIndex, 2);
    });

    test('没设 AB 时是普通播放，播到结尾停下', () async {
      final h = Harness();
      await h.engine.togglePlay();
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.ticks, isEmpty);
      await h.run(const Duration(seconds: 61));
      expect(h.engine.phase, PracticePhase.finished);
    });
  });

  group('倒计时', () {
    test('按秒：数完才开始播', () async {
      final h = Harness(
        config: const PracticeConfig(
          countdownType: CountdownType.seconds,
          countdownSeconds: 3,
        ),
      );
      h.engine
        ..setA(const Duration(seconds: 10))
        ..setB(const Duration(seconds: 12));
      await h.run(const Duration(milliseconds: 10));

      await h.engine.togglePlay();
      expect(h.engine.phase, PracticePhase.countdown);
      expect(h.engine.countdownRemaining, 3);
      expect(h.player.playing, isFalse);

      await h.run(const Duration(milliseconds: 2900));
      expect(h.engine.phase, PracticePhase.countdown);
      expect(h.engine.countdownRemaining, 1);
      expect(h.player.playing, isFalse);

      await h.run(const Duration(milliseconds: 200));
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.ticks, [3, 2, 1]);
    });

    test('选“仅第一遍”时只倒计时一次', () async {
      final h = Harness(
        config: const PracticeConfig(
          countdownType: CountdownType.seconds,
          countdownSeconds: 3,
          countdownTrigger: CountdownTrigger.firstLoopOnly,
        ),
      );
      h.engine
        ..setA(const Duration(seconds: 10))
        ..setB(const Duration(seconds: 11));
      await h.engine.togglePlay();
      await h.run(const Duration(seconds: 8));
      expect(h.ticks, [3, 2, 1]);
      expect(h.engine.loopIndex, greaterThan(3));
    });

    test('默认每一遍开头都倒计时', () async {
      final h = Harness(
        config: const PracticeConfig(
          countdownType: CountdownType.seconds,
          countdownSeconds: 3,
          repeatCount: 3,
        ),
      );
      h.engine
        ..setA(const Duration(seconds: 10))
        ..setB(const Duration(seconds: 11));
      await h.engine.togglePlay();
      await h.run(const Duration(seconds: 15));
      expect(h.ticks, [3, 2, 1, 3, 2, 1, 3, 2, 1]);
      expect(h.engine.phase, PracticePhase.finished);
    });

    test('有休息时先休息，再倒计时，再播', () async {
      final h = Harness(
        config: const PracticeConfig(
          countdownType: CountdownType.seconds,
          countdownSeconds: 3,
          restSeconds: 2,
          repeatCount: 2,
        ),
      );
      h.engine
        ..setA(const Duration(seconds: 10))
        ..setB(const Duration(seconds: 11));
      await h.engine.togglePlay();
      // 第一遍：倒计时 3 秒 + 播 1 秒。
      await h.run(const Duration(milliseconds: 4100));
      expect(h.engine.phase, PracticePhase.resting);
      expect(h.engine.loopIndex, 2);
      await h.run(const Duration(seconds: 2));
      expect(h.engine.phase, PracticePhase.countdown);
      expect(h.player.playing, isFalse);
      await h.run(const Duration(seconds: 3));
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.ticks, [3, 2, 1, 3, 2, 1]);
    });

    test('按拍：间隔跟随 BPM 和播放速度', () async {
      // 120 BPM、0.5 倍速 → 每拍 1 秒，4 拍共 4 秒。
      final h = Harness(
        config: const PracticeConfig(
          countdownType: CountdownType.beats,
          countdownBeats: 4,
          speed: 0.5,
        ),
      );
      h.engine
        ..setBpm(120)
        ..setA(const Duration(seconds: 10))
        ..setB(const Duration(seconds: 12));
      await h.engine.togglePlay();
      await h.run(const Duration(milliseconds: 3900));
      expect(h.engine.phase, PracticePhase.countdown);
      await h.run(const Duration(milliseconds: 200));
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.ticks, [4, 3, 2, 1]);
    });

    test('按拍但没有 BPM 时退回按秒', () async {
      final h = Harness(
        config: const PracticeConfig(
          countdownType: CountdownType.beats,
          countdownSeconds: 5,
        ),
      );
      h.engine.setA(const Duration(seconds: 10));
      await h.engine.togglePlay();
      expect(h.engine.countdownRemaining, 5);
    });

    test('倒计时中按播放键会取消', () async {
      final h = Harness();
      h.engine.setA(const Duration(seconds: 10));
      await h.engine.togglePlay();
      expect(h.engine.phase, PracticePhase.countdown);
      await h.engine.togglePlay();
      expect(h.engine.phase, PracticePhase.idle);
      await h.run(const Duration(seconds: 10));
      expect(h.player.playing, isFalse);
    });
  });

  group('速度', () {
    test('渐进加速：每 2 遍加 0.1，到目标为止', () async {
      final h = Harness(
        config: noCountdown.copyWith(
          trainerEnabled: true,
          trainerStart: 0.6,
          trainerTarget: 0.8,
          trainerStep: 0.1,
          trainerEveryLoops: 2,
        ),
      );
      h.engine
        ..setA(const Duration(seconds: 10))
        ..setB(const Duration(seconds: 11));
      await h.engine.togglePlay();
      expect(h.engine.currentSpeed, closeTo(0.6, 1e-9));

      final seen = <int, double>{};
      for (var i = 0; i < 2000 && h.engine.loopIndex < 8; i++) {
        await h.run(const Duration(milliseconds: 10));
        seen[h.engine.loopIndex] = h.engine.currentSpeed;
      }
      expect(seen[1], closeTo(0.6, 1e-9));
      expect(seen[2], closeTo(0.6, 1e-9));
      expect(seen[3], closeTo(0.7, 1e-9));
      expect(seen[4], closeTo(0.7, 1e-9));
      expect(seen[5], closeTo(0.8, 1e-9));
      expect(seen[7], closeTo(0.8, 1e-9));
    });

    test('速度限制在 0.25～1.5 并对齐到 0.05', () {
      expect(snapSpeed(0.1), closeTo(0.25, 1e-9));
      expect(snapSpeed(3), closeTo(1.5, 1e-9));
      expect(snapSpeed(0.73), closeTo(0.75, 1e-9));
      expect(snapSpeed(0.72), closeTo(0.7, 1e-9));
    });

    test('手动调速立即作用到播放器', () async {
      final h = Harness();
      await h.engine.setSpeed(0.5);
      expect(h.player.speed, closeTo(0.5, 1e-9));
      expect(h.engine.config.speed, closeTo(0.5, 1e-9));
    });
  });

  group('设置 A/B 点', () {
    test('B 早于 A 时自动交换', () {
      final h = Harness();
      h.engine
        ..setA(const Duration(seconds: 20))
        ..setB(const Duration(seconds: 10));
      expect(h.engine.a, const Duration(seconds: 10));
      expect(h.engine.b, const Duration(seconds: 20));
    });

    test('两点至少相隔 0.5 秒', () {
      final h = Harness();
      h.engine
        ..setA(const Duration(seconds: 10))
        ..setB(const Duration(milliseconds: 10100));
      expect(h.engine.b! - h.engine.a!, kMinSegment);
    });

    test('靠近视频结尾时把 A 往前拉', () {
      final h = Harness();
      h.engine
        ..setA(const Duration(milliseconds: 59900))
        ..setB(const Duration(seconds: 60));
      expect(h.engine.b, const Duration(seconds: 60));
      expect(h.engine.a, const Duration(milliseconds: 59500));
    });

    test('微调不会超出视频范围', () {
      final h = Harness();
      h.engine.setA(const Duration(milliseconds: 50));
      h.engine.nudgeA(const Duration(milliseconds: -500));
      expect(h.engine.a, Duration.zero);
    });
  });

  group('其他', () {
    test('敲击测速', () {
      final h = Harness();
      for (var i = 0; i < 5; i++) {
        h.engine.tapTempo(Duration(milliseconds: 500 * i));
      }
      expect(h.engine.bpm, closeTo(120, 0.01));
    });

    test('暂停后继续不会重新倒计时', () async {
      final h = Harness(
        config: const PracticeConfig(
          countdownType: CountdownType.seconds,
          countdownSeconds: 3,
        ),
      );
      h.engine
        ..setA(const Duration(seconds: 10))
        ..setB(const Duration(seconds: 20));
      await h.engine.togglePlay();
      await h.run(const Duration(seconds: 4));
      expect(h.engine.phase, PracticePhase.playing);

      await h.engine.togglePlay();
      expect(h.engine.phase, PracticePhase.paused);
      await h.engine.togglePlay();
      expect(h.engine.phase, PracticePhase.playing);
      expect(h.ticks, [3, 2, 1]);
    });

    test('配置和段落可以存取', () {
      const cfg = PracticeConfig(
        speed: 0.75,
        repeatCount: 10,
        restSeconds: 5,
        endAction: EndAction.backToA,
        leadInSeconds: 1.5,
        countdownType: CountdownType.beats,
        countdownBeats: 8,
        countdownTrigger: CountdownTrigger.firstLoopOnly,
        countdownSound: false,
        trainerEnabled: true,
      );
      const seg = Segment(
        id: 'x',
        name: '副歌',
        a: Duration(milliseconds: 1234),
        b: Duration(milliseconds: 5678),
        config: cfg,
      );
      final back = Segment.fromJson(seg.toJson());
      expect(back.name, '副歌');
      expect(back.a, seg.a);
      expect(back.b, seg.b);
      expect(back.config.toJson(), cfg.toJson());
    });

    test('时间格式', () {
      expect(formatTime(const Duration(milliseconds: 65300)), '1:05.3');
      expect(formatTime(Duration.zero), '0:00.0');
    });
  });

  group('驱动和状态', () {
    test('离终点远时不每帧查询播放位置，但进度照常更新', () async {
      final h = Harness(config: noCountdown);
      h.engine
        ..setA(Duration.zero)
        ..setB(const Duration(seconds: 50));
      await h.engine.togglePlay();
      h.player.positionCalls = 0;
      await h.run(const Duration(seconds: 10)); // 1000 帧
      expect(h.player.positionCalls, lessThan(60));
      final shown = h.engine.position.value;
      expect((shown - h.player.pos).inMilliseconds.abs(), lessThan(30));
    });

    test('接近 B 点时每帧精确查询，跳回不晚于一帧', () async {
      final h = Harness(config: noCountdown);
      h.engine
        ..setA(const Duration(seconds: 5))
        ..setB(const Duration(seconds: 8));
      await h.engine.togglePlay();
      await h.run(const Duration(milliseconds: 3010));
      expect(h.engine.loopIndex, 2);
      expect(h.player.seeks.last, const Duration(seconds: 5));
      // 跳回后已经播了一点点，不会超过两帧。
      expect(
        h.player.pos - const Duration(seconds: 5),
        lessThanOrEqualTo(const Duration(milliseconds: 20)),
      );
    });

    test('恢复上次的 A/B 点和设置', () async {
      final h = Harness();
      await h.engine.restore(
        a: const Duration(seconds: 3),
        b: const Duration(seconds: 9),
        config: const PracticeConfig(speed: 0.75, repeatCount: 4),
        loopEnabled: false,
        bpm: 120,
      );
      expect(h.engine.a, const Duration(seconds: 3));
      expect(h.engine.b, const Duration(seconds: 9));
      expect(h.engine.config.repeatCount, 4);
      expect(h.engine.loopEnabled, isFalse);
      expect(h.engine.bpm, 120);
      expect(h.player.speed, 0.75);
      expect(h.player.pos, const Duration(seconds: 3));
      expect(h.engine.phase, PracticePhase.idle);
    });

    test('逐帧按真实帧率步进', () async {
      final player = FakePlayer();
      final engine = PracticeEngine(
        player,
        frameStep: const Duration(microseconds: 16667),
      );
      await engine.stepFrame(1);
      expect(player.pos, const Duration(microseconds: 16667));
      await engine.stepFrame(-1);
      expect(player.pos, Duration.zero);
    });

    test('有时钟时用时钟计时，不受逐帧驱动停过的影响', () async {
      var clock = const Duration(seconds: 100);
      final player = FakePlayer();
      final engine = PracticeEngine(
        player,
        config: const PracticeConfig(countdownSeconds: 3),
        clock: () => clock,
      );
      engine.setA(const Duration(seconds: 1));
      // 驱动停了很久，最近一次 tick 还是 0 秒。
      await engine.togglePlay();
      expect(engine.phase, PracticePhase.countdown);
      clock += const Duration(milliseconds: 500);
      await engine.tick(Duration.zero);
      expect(engine.countdownRemaining, 3);
      clock += const Duration(milliseconds: 600);
      await engine.tick(Duration.zero);
      expect(engine.countdownRemaining, 2);
    });
  });
}
