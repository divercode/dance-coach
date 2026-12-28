// BUG-07 2.6：速度变过以后第一次开始，起播不能变晚，第一拍照样对准（UT-10～UT-12）。
//
// 跑真正的播放页、引擎、节拍器（PlayerHarness）。假播放器照真插件：换速度时已经缓冲的 0.5 秒
// 按旧速度放、跳到同一毫秒什么都不做；这里再加上"跳转后要从前一个关键帧解码，过
// 100 / 300 / 600ms 才能接着放"。
//
// 每种情况和"速度没变"的同一流程比：量到的起播延迟、"一"念出来的时刻减去视频真正走起来的
// 时刻，两者都要相差 ≤ 20ms。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/player_harness.dart';

/// 念的是几：每个声音对应的拍号。
final Map<int, int> _number = {
  for (var n = 1; n <= 8; n++)
    for (final level in ClickLevel.values)
      ClickSound.indexFor(MetronomeSound.voice, n, level): n,
};

const _a = 8;

/// 一次开始的结果。
typedef _Start = ({int latencyMs, int beatMs});

/// 按 [press] 开始，等视频从按下时停着的地方真正走起来：量起播延迟（app 记下的最后一个
/// 样本）和"一"（这一拍念的数）比视频走起来早 / 晚多少。
Future<_Start> _measure(
  PlayerHarness p,
  Future<void> Function(PlayerHarness p) press,
  double speed,
) async {
  final clicksBefore = p.clicks.length;
  final samplesBefore = _samples().length;
  final contBefore = _samples(StartKind.cont).length;
  // 停着的地方（刚打开、练完是 A 点，暂停是暂停的地方）。开始时引擎会跳到 A 点。
  final from = p.engine.phase == PracticePhase.paused ? p.position : sec(_a);
  await press(p);
  // 等视频从 A 点走起来（倒计时、提前起播都在这里面）。
  Duration? moved;
  final limit = p.now + sec(20);
  while (p.now < limit) {
    final t = p.now;
    await p.advance(ms(5), step: ms(5));
    if (p.engine.phase == PracticePhase.playing && p.player.playing) {
      final pos = p.position;
      if (pos > from && pos < from + sec(1)) {
        // 这 5ms 里走出去了：按速度倒推走起来的时刻。
        final run = Duration(
          microseconds: ((pos - from).inMicroseconds / speed).round(),
        );
        moved = t + ms(5) - run;
        break;
      }
    }
  }
  expect(moved, isNotNull, reason: '视频没有走起来');
  // 再走一会儿，让"一"念出来、起播延迟记下来。
  await p.advance(ms(1500));
  // 视频走起来以后念的第一声（暂停后继续时不一定是"一"）；倒计时念的数在它前面。
  final one = p.clicks
      .skip(clicksBefore)
      .where((c) => _number[c.sound] != null && c.at >= moved! - ms(300))
      .firstOrNull;
  expect(one, isNotNull, reason: '视频走起来以后没念数');
  // 播着暂停再继续记在"接着播"那一份（BUG-09 第三版 2.6）。
  final c = _samples(StartKind.cont);
  final s = c.length > contBefore ? c : _samples();
  expect(
    s.length,
    greaterThan(identical(s, c) ? contBefore : samplesBefore),
    reason: '这次起播没量到延迟',
  );
  return (latencyMs: s.last, beatMs: (one!.at - moved!).inMilliseconds);
}

List<int> _samples([StartKind kind = StartKind.resume]) => StartLatencyTracker
    .instance
    .model
    .samples(StartLatencyTracker.instance.output, kind);

/// 打开播放页：A=8、B=12 秒，120 BPM，开着报数，按拍倒计时（4 拍），速度 [speed]。
Future<PlayerHarness> _open(
  WidgetTester tester,
  int decodeMs, {
  double speed = 1,
  PracticeConfig? config,
}) async {
  final p = await open(
    tester,
    a: _a,
    b: 12,
    duration: sec(120),
    metronome: ticking,
    config:
        config ??
        PracticeConfig(
          speed: speed,
          countdownType: CountdownType.beats,
          countdownBeats: 4,
        ),
  );
  p.video.seekDecode = ms(decodeMs);
  return p;
}

Future<void> _stop(WidgetTester tester, PlayerHarness p) async {
  await tester.pumpWidget(const SizedBox());
  await p.advance(ms(300));
}

void main() {
  for (final decode in [100, 300, 600]) {
    group('关键帧要解码 ${decode}ms', () {
      /// 速度一直是 1×、直接开始：作为基准。
      Future<_Start> baseline(WidgetTester tester) async {
        final p = await _open(tester, decode);
        final r = await _measure(p, pressPlay, 1);
        await _stop(tester, p);
        return r;
      }

      void same(_Start got, _Start base, String what) {
        // ignore: avoid_print
        print(
          '解码 ${decode}ms $what：起播 ${got.latencyMs}ms（基准 ${base.latencyMs}），'
          '"一"比视频 ${got.beatMs}ms（基准 ${base.beatMs}）',
        );
        expect(
          (got.latencyMs - base.latencyMs).abs(),
          lessThanOrEqualTo(20),
          reason: '$what：起播变晚了',
        );
        expect(
          (got.beatMs - base.beatMs).abs(),
          lessThanOrEqualTo(20),
          reason: '$what："一"没对上',
        );
      }

      testWidgets('UT-10 打开就是 0.5×，按拍倒计时后开始', (tester) async {
        final base = await baseline(tester);
        final p = await _open(tester, decode, speed: 0.5);
        same(await _measure(p, pressPlay, 0.5), base, '打开就是 0.5×');
        await _stop(tester, p);
      });

      testWidgets('UT-10 停着改成 0.5×，过 1 秒再开始', (tester) async {
        final base = await baseline(tester);
        final p = await _open(tester, decode);
        await p.engine.setSpeed(0.5);
        await p.advance(ms(1000));
        same(await _measure(p, pressPlay, 0.5), base, '停着改成 0.5×');
        await _stop(tester, p);
      });

      testWidgets('UT-10 1× 放着暂停，改成 0.75×，过 1 秒再继续', (tester) async {
        // 基准：同样暂停再继续，速度不变。
        Future<_Start> pauseResume(double next) async {
          final p = await _open(tester, decode);
          // BUG-09 第三版 2.6：播着暂停再继续单独记一份（没有样本时用 0）。假播放器暂停以后不多放，
          // 接着播和起播一样要 playLatency：当作已经学过了，基准才准。
          for (var i = 0; i < 3; i++) {
            StartLatencyTracker.instance.record(
              StartKind.cont,
              p.video.playLatency,
            );
          }
          await pressPlay(p);
          await p.advanceUntil(
            () =>
                p.engine.phase == PracticePhase.playing &&
                p.position >= sec(_a + 1),
          );
          await pressPlay(p); // 暂停
          await p.advance(ms(300));
          expect(p.engine.phase, PracticePhase.paused);
          if (next != 1) await p.engine.setSpeed(next);
          await p.advance(ms(1000));
          final r = await _measure(p, pressPlay, next);
          await _stop(tester, p);
          return r;
        }

        final base = await pauseResume(1);
        same(await pauseResume(0.75), base, '暂停时改成 0.75×');
      });
    });
  }

  testWidgets('UT-11 渐进加速、每遍休息 2 秒练 6 遍：起播延迟的估计没被带偏，再用 1× 开始第一拍照样准', (
    tester,
  ) async {
    const decode = 300;
    // 基准：没练过渐进加速，1× 开始。
    final p0 = await _open(tester, decode);
    final base = await _measure(p0, pressPlay, 1);
    await _stop(tester, p0);

    final p = await _open(
      tester,
      decode,
      config: const PracticeConfig(
        countdownType: CountdownType.off,
        restSeconds: 2,
        trainerEnabled: true,
        trainerStart: 0.5,
        trainerTarget: 1.0,
        trainerStep: 0.05,
        trainerEveryLoops: 1,
        repeatCount: 6,
      ),
    );
    final before = StartLatencyTracker.instance.estimate(StartKind.resume);
    await pressPlay(p);
    await p.advanceUntil(
      () => p.engine.phase == PracticePhase.finished,
      timeout: sec(120),
    );
    final after = StartLatencyTracker.instance.estimate(StartKind.resume);
    // ignore: avoid_print
    print('渐进加速 6 遍：估计 ${before.inMilliseconds} → ${after.inMilliseconds}ms');
    expect(
      (after - before).inMilliseconds.abs(),
      lessThanOrEqualTo(20),
      reason: '估计值被带偏了',
    );
    await _stop(tester, p);

    // 接着用 1× 按拍倒计时开始（新打开，估计值是共用的）。
    final p2 = await _open(tester, decode);
    final r = await _measure(p2, pressPlay, 1);
    // ignore: avoid_print
    print('之后 1× 开始："一"比视频 ${r.beatMs}ms（基准 ${base.beatMs}）');
    expect((r.beatMs - base.beatMs).abs(), lessThanOrEqualTo(20));
    await _stop(tester, p2);
  });

  for (final decode in [100, 300, 600]) {
    testWidgets(
      'UT-12 新视频（没有存档），默认 0.5×，不倒计时直接开始：起播和默认 1× 时一样（解码 ${decode}ms）',
      (tester) async {
        Future<int> firstLatency(double speed) async {
          final p = await pumpPlayer(
            tester,
            state: null,
            duration: sec(120),
            defaults: PracticeConfig(
              speed: speed,
              countdownType: CountdownType.off,
            ),
          );
          p.video.seekDecode = ms(decode);
          await p.advance(sec(2)); // 新视频会自动识别节拍，先让它跑完
          final before = _samples().length;
          await pressPlay(p);
          await p.advance(sec(2));
          final s = _samples();
          expect(s.length, greaterThan(before), reason: '没量到起播延迟');
          await _stop(tester, p);
          return s.last;
        }

        final base = await firstLatency(1);
        final got = await firstLatency(0.5);
        // ignore: avoid_print
        print('新视频默认 0.5×（解码 ${decode}ms）：起播 ${got}ms（默认 1× 时 ${base}ms）');
        expect((got - base).abs(), lessThanOrEqualTo(20));
      },
    );
  }
}
