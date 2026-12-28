import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

/// OPT-03 循环起点的第一拍：不晚（AC-1、AC-2）、不丢（AC-3）、不重复（AC-4）。
///
/// 把练习引擎和节拍器驱动按界面里的接法连起来，用假时钟逐毫秒推进：
/// 记下视频每播到一拍的时刻，和每个字"听起来"的时刻（发声 + 听感起点 + 声音提前量）对照。

Duration ms(int v) => Duration(milliseconds: v);
Duration sec(num v) => Duration(microseconds: (v * 1e6).round());

final Map<String, int> onsets =
    ((jsonDecode(File('assets/voice/onsets.json').readAsStringSync())
                as Map)['onsetMs']
            as Map)
        .cast<String, int>();

/// 和 [ClickSound.leadFor] 一样的规则：1 拍重音版 a1，5 拍（次重音）a5，其他普通版。
Duration onsetOf(int n, ClickLevel level) => Duration(
  milliseconds:
      onsets[n == 1 && level == ClickLevel.strong
          ? 'a1'
          : n == 5 && level == ClickLevel.medium
          ? 'a5'
          : 'n$n']!,
);

class FakePlayer implements PlayerPort {
  FakePlayer(this.clock);

  final Duration Function() clock;
  @override
  final Duration duration = const Duration(seconds: 120);
  Duration pos = Duration.zero;
  bool playing = false;
  double speed = 1.0;

  /// 起播、跳转后过这么久视频才真正走起来（OPT-04 3.5）。
  Duration latency = Duration.zero;

  /// 跳转后过这么久才接着走（OPT-05：跳回和起播的延迟可能不同）；不设时和 [latency] 一样。
  Duration? seekLatency;

  /// 按跳去的位置给跳回延迟（BUG-03：每一段离前一个关键帧远近不同）；给了时优先用它。
  Duration Function(Duration target)? seekLatencyFor;

  /// 每次发播放命令的时刻（OPT-05：看视频是不是提前起播）。
  final List<Duration> playCalls = [];

  /// 每次发跳转命令的时刻和目标（OPT-07：看是不是提前跳回）。
  final List<(Duration, Duration)> seekCalls = [];

  /// 跳转后这么久里，查位置还报旧位置。
  Duration staleFor = Duration.zero;

  Duration _moveAt = Duration.zero;
  Duration _staleUntil = Duration.zero;
  Duration _old = Duration.zero;

  /// 这一刻视频在不在走。
  bool get moving => playing && clock() >= _moveAt;

  @override
  Future<Duration> position() async => clock() < _staleUntil ? _old : pos;
  @override
  Future<void> play() async {
    playing = true;
    playCalls.add(clock());
    _moveAt = clock() + latency;
  }

  @override
  Future<void> pause() async => playing = false;
  @override
  Future<void> seekTo(Duration p) async {
    seekCalls.add((clock(), p));
    _old = pos;
    _staleUntil = clock() + staleFor;
    pos = p;
    _moveAt = clock() + (seekLatencyFor?.call(p) ?? seekLatency ?? latency);
  }

  @override
  Future<void> setSpeed(double s) async => speed = s;
}

/// 120 BPM：一拍 0.5 秒，一个八拍 4 秒；"1"在 0、4、8、12……秒。
const o3Grid = BeatGrid(bpm: 120);
const grid = o3Grid;

class Sim {
  Sim(
    this.async, {
    PracticeConfig config = const PracticeConfig(
      countdownType: CountdownType.off,
    ),
    this.leadMs = 0,
    bool preRoll = true,
    this.frame = const Duration(milliseconds: 10),
    this.grid = o3Grid,
  }) {
    settings = MetronomeSettings(enabled: true, soundLeadMs: leadMs);
    driver = MetronomeDriver((level, _, n) {
      heard.add((now + onsetOf(n, level) + ms(leadMs), n));
    }, soundLead: onsetOf);
    engine = PracticeEngine(player, config: config, clock: () => now);
    // 和界面一样：这一遍开头的"一"还没响时引擎不排下一次跳回（OPT-08 2.1）。
    engine.firstBeatPending = driver.primePendingFor;
    engine.setGrid(grid);
    engine.addListener(() {
      final p = engine.phase;
      if (p != PracticePhase.playing) driver.reset();
      if (p == PracticePhase.idle ||
          p == PracticePhase.paused ||
          p == PracticePhase.finished) {
        driver.cancelPrime();
      }
    });
    if (preRoll) {
      engine.preRoll = (from, speed, serial, latency) {
        final d = driver.startDelay(
          grid: grid,
          settings: settings,
          soundLeadMs: beatLeadMs,
          from: from,
          speed: speed,
          latency: latency,
        );
        driver.prime(
          grid: grid,
          settings: settings,
          soundLeadMs: beatLeadMs,
          from: from,
          at: now + d + latency, // 视频在"发命令 + 起播延迟"时走起来（OPT-05）
          speed: speed,
          serial: serial,
          now: now,
          until: engine.loopB,
        );
        return d;
      };
    }
  }

  final FakeAsync async;
  final BeatGrid grid;
  final int leadMs;

  /// 和界面一样：直接循环的段太短时，节拍器用的提前量不超过引擎给的上限（OPT-08 Y2）。
  /// 听到的时刻仍按真实的 [leadMs] 算。
  int get beatLeadMs => driver.loopLeadMs(
    leadMs: leadMs,
    limit: engine.loopLeadLimit,
    grid: grid,
    settings: settings,
    from: engine.startPoint,
    speed: engine.currentSpeed,
  );
  final Duration frame;
  late final MetronomeSettings settings;
  late final player = FakePlayer(() => async.elapsed);
  late final PracticeEngine engine;
  late final MetronomeDriver driver;

  /// 每个字听起来的时刻和拍号。
  final List<(Duration, int)> heard = [];

  /// 视频播到每一拍的时刻和拍号。
  final List<(Duration, int)> crossings = [];

  Duration get now => async.elapsed;

  void _frame() {
    engine.tick(now);
    final p = engine.plannedStart;
    if (p != null) {
      driver.prime(
        grid: grid,
        settings: settings,
        soundLeadMs: beatLeadMs,
        from: p.from,
        at: p.at,
        speed: p.speed,
        serial: p.serial,
        now: now,
        until: engine.loopB,
      );
    } else {
      driver.dropUnstarted(engine.startSerial);
    }
    driver.onFrame(
      grid: grid,
      settings: settings,
      soundLeadMs: beatLeadMs,
      position: engine.positionNow,
      speed: engine.currentSpeed,
      playing: engine.phase == PracticePhase.playing && engine.positionSettled,
      holding: engine.phase == PracticePhase.playing && !engine.positionSettled,
      wall: now,
      cutAt: engine.cutAt,
      cutLead: engine.jumpLead, // 和界面一样（OPT-07 3.1）
    );
  }

  /// 逐毫秒推进 [d]，每 [frame] 驱动一帧。
  Duration? _lastEnd;

  void run(Duration d) {
    final end = now + d;
    while (now < end) {
      async.elapse(ms(1));
      if (player.moving) {
        final from = player.pos;
        final to = from + Duration(microseconds: (1000 * player.speed).round());
        // (from, to] 之间的拍子：视频播到了它；刚开始播或刚跳过来时 from 本身也算。
        final fresh = _lastEnd != from;
        for (
          var i = grid.beatIndexAt(from).floor();
          grid.beatTime(i) <= to;
          i++
        ) {
          final t = grid.beatTime(i);
          if (t > from || (fresh && t == from)) {
            crossings.add((now, grid.beat(i).number));
          }
        }
        player.pos = to;
        _lastEnd = to;
      }
      if (now.inMilliseconds % frame.inMilliseconds == 0) _frame();
    }
  }

  /// 每个听到的字和视频播到同一个拍号最近的那一刻差多少毫秒。
  List<(int, int)> offsets() => [
    for (final (t, n) in heard)
      if (crossings.any((c) => c.$2 == n))
        (
          n,
          crossings
              .where((c) => c.$2 == n)
              .map((c) => (t - c.$1).inMilliseconds)
              .reduce((a, b) => a.abs() <= b.abs() ? a : b),
        ),
  ];

  int countOnes() => heard.where((h) => h.$2 == 1).length;
}

void main() {
  voiceLoudnessTests();

  test('UT-01：告诉驱动"将在 t 时从 A 开始播"，第一拍的发声时刻 = t − 声音提前量 − 字的起点', () {
    fakeAsync((async) {
      final fired = <(Duration, int)>[];
      final d = MetronomeDriver(
        (level, _, n) => fired.add((async.elapsed, n)),
        soundLead: onsetOf,
      );
      d.prime(
        grid: grid,
        settings: const MetronomeSettings(enabled: true, soundLeadMs: 30),
        from: sec(8),
        at: ms(1000),
        speed: 1.0,
        serial: 1,
        now: Duration.zero,
      );
      async.elapse(ms(1200));
      expect(fired, [(ms(1000 - 30 - onsets['a1']!), 1)]);
    });
  });

  group('AC-1 循环开头的"一"', () {
    void expectOnTime(Sim s, {int tolerance = 15}) {
      for (final (n, off) in s.offsets()) {
        expect(
          off.abs(),
          lessThanOrEqualTo(tolerance),
          reason: '"$n" 偏了 ${off}ms，${s.offsets()}',
        );
      }
    }

    test('UT-03 / TC-03：直接跳回，每遍开头的"一"只念一次、不晚；最后一遍 B 点照常念一次', () {
      fakeAsync((async) {
        final s = Sim(
          async,
          config: const PracticeConfig(
            countdownType: CountdownType.off,
            repeatCount: 3,
          ),
        );
        s.engine
          ..setA(sec(8))
          ..setB(sec(12));
        s.engine.togglePlay();
        s.run(sec(13));
        expect(s.engine.phase, PracticePhase.finished);
        // 3 遍开头各一次，加最后停在 B 点那一拍。
        expect(s.countOnes(), 4, reason: '${s.heard}');
        expect(s.heard.length, 3 * 8 + 1);
        expectOnTime(s);
      });
    });

    test('TC-02：休息后的第一拍不晚', () {
      fakeAsync((async) {
        final s = Sim(
          async,
          config: const PracticeConfig(
            countdownType: CountdownType.off,
            repeatCount: 3,
            restSeconds: 1,
          ),
        );
        s.engine
          ..setA(sec(8))
          ..setB(sec(12));
        s.engine.togglePlay();
        s.run(sec(16));
        expect(s.engine.phase, PracticePhase.finished);
        expect(s.countOnes(), 4);
        expectOnTime(s);
      });
    });

    test('TC-01：按拍倒计时后的第一拍不晚（声音提前量 40ms，半速）', () {
      fakeAsync((async) {
        final s = Sim(
          async,
          leadMs: 40,
          config: const PracticeConfig(
            countdownType: CountdownType.beats,
            countdownBeats: 4,
            repeatCount: 2,
            speed: 0.5,
          ),
        );
        s.engine
          ..setA(sec(8))
          ..setB(sec(12));
        s.engine.togglePlay();
        s.run(sec(26));
        expect(s.engine.phase, PracticePhase.finished);
        expect(s.countOnes(), 3);
        expectOnTime(s);
      });
    });

    test('分解练习换步时，下一步开头的"一"也提前安排', () {
      fakeAsync((async) {
        final s = Sim(
          async,
          config: const PracticeConfig(
            countdownType: CountdownType.off,
            repeatCount: 1,
            drillMode: DrillMode.build,
          ),
        );
        s.engine
          ..setA(sec(8))
          ..setB(sec(16));
        s.engine.togglePlay();
        s.run(sec(13));
        expect(s.engine.phase, PracticePhase.finished);
        // 第 1 步 1 组、第 2 步 2 组，最后 B 点一次。
        expect(s.countOnes(), 4, reason: '${s.heard}');
        expectOnTime(s);
      });
    });
  });

  group('AC-2 / AC-3 点播放', () {
    test('TC-04：停在"1"上点播放，视频稍等一下，"一"不晚', () {
      fakeAsync((async) {
        final s = Sim(async);
        s.engine.seek(sec(8));
        s.run(ms(50));
        s.engine.togglePlay();
        s.run(sec(2));
        expect(s.heard.first.$2, 1);
        for (final (_, off) in s.offsets()) {
          expect(off.abs(), lessThanOrEqualTo(15));
        }
      });
    });

    // 测试评审 R1：声音提前量大于 0 时也不能丢拍，按 0、30、100ms 三档。
    for (final (lead, n) in [
      for (final l in [0, 30, 100])
        for (final n in [1, 3, 4, 7]) (l, n),
    ]) {
      test(
        "UT-02 / TC-05：提前量 ${lead}ms，从\"${['', '一', '二', '三', '四', '五', '六', '七'][n]}\"开始播放，这一拍会念、不晚",
        () {
          fakeAsync((async) {
            final s = Sim(async, leadMs: lead);
            s.engine.seek(grid.beatTime(8 + n - 1));
            s.run(ms(50));
            s.engine.togglePlay();
            s.run(sec(1));
            expect(s.heard.first.$2, n);
            expect(s.offsets().first.$2.abs(), lessThanOrEqualTo(15));
          });
        },
      );

      test("UT-02：提前量 ${lead}ms、没有提前安排（只靠逐帧）时从\"$n\"开始，这一拍也不会被跳过", () {
        fakeAsync((async) {
          final s = Sim(async, leadMs: lead, preRoll: false);
          s.engine.seek(grid.beatTime(8 + n - 1));
          s.run(ms(50));
          s.engine.togglePlay();
          s.run(sec(1));
          expect(s.heard.first.$2, n);
        });
      });
    }
  });

  test('UT-04 / TC-06：不循环时经过 B 点，B 点那拍照常念', () {
    fakeAsync((async) {
      final s = Sim(async);
      s.engine
        ..setA(sec(8))
        ..setB(sec(12))
        ..setLoopEnabled(false);
      s.engine.seek(sec(10));
      s.run(ms(50));
      s.engine.togglePlay();
      s.run(sec(3));
      expect(s.heard.map((h) => h.$2).take(6), [5, 6, 7, 8, 1, 2]);
    });
  });

  test('暂停后不会冒出提前安排的那一声', () {
    fakeAsync((async) {
      final s = Sim(
        async,
        config: const PracticeConfig(
          countdownType: CountdownType.beats,
          countdownBeats: 4,
        ),
      );
      s.engine
        ..setA(sec(8))
        ..setB(sec(12));
      s.engine.togglePlay();
      s.run(ms(1000));
      s.engine.togglePlay(); // 倒计时中取消
      s.run(sec(2));
      expect(s.heard, isEmpty);
    });
  });
}

/// 素材的 16 位样本（44 字节文件头之后）。
Float64List voiceSamples(String name) {
  final b = File('assets/voice/$name.wav').readAsBytesSync();
  final d = ByteData.sublistView(b);
  return Float64List.fromList([
    for (var i = 0; i < (b.length - 44) ~/ 2; i++)
      d.getInt16(44 + i * 2, Endian.little) / 32768,
  ]);
}

double toDb(double v) => 20 * math.log(v) / math.ln10;

void voiceLoudnessTests() {
  test('UT-05 / AC-5：普通版响度 ≥ −12dB，没有削波；重音版高 3～4dB', () {
    double rmsDb(String n) {
      final c = voiceSamples(n);
      return toDb(math.sqrt(c.fold(0.0, (s, v) => s + v * v) / c.length));
    }

    for (final n in [for (var i = 1; i <= 8; i++) 'n$i', 'a1', 'a5']) {
      final c = voiceSamples(n);
      final peak = c.fold(0.0, (m, v) => math.max(m, v.abs()));
      // 峰值上限 −0.2dB：没有样本顶到满幅。
      expect(
        peak,
        lessThan(0.99),
        reason: '$n 峰值 ${toDb(peak).toStringAsFixed(2)}dB',
      );
      if (n.startsWith('n')) {
        expect(rmsDb(n), greaterThanOrEqualTo(-12.0), reason: n);
      }
    }
    expect(rmsDb('a1') - rmsDb('n1'), inInclusiveRange(3.0, 4.0));
    expect(rmsDb('a5') - rmsDb('n5'), inInclusiveRange(3.0, 4.0));
  });
}
