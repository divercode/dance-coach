// BUG-08 跳到别处马上接着放，第一声报数对得上（真正的播放页 + 引擎 + 节拍器）。
//
// 假播放器照真插件：跳转后要从前一个关键帧解码到目标（每 5 秒一个关键帧，65ms + 每帧 1.5ms，
// 30 帧），这期间 isBuffering 是 true；换速度时已缓冲的 0.5 秒按旧速度放；跳到同一毫秒什么都不做。
//
// "差"：念出这一拍的时刻 − 视频真正放到这一拍的时刻，再减去"停在 A 点直接点播放"的同一个差
// （平时每一遍都有的固定差）。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/player_harness.dart';

final Map<int, int> _number = {
  for (var n = 1; n <= 8; n++)
    for (final level in ClickLevel.values)
      ClickSound.indexFor(MetronomeSound.voice, n, level): n,
};

/// 每 5 秒一个关键帧：从前一个关键帧解码到 [t] 要 65ms + 每帧 1.5ms（30 帧）。乘 [k] 倍。
Duration Function(Duration) _gop5({double k = 1}) => (t) {
  final key = (t.inMilliseconds ~/ 5000) * 5000;
  final frames = (t.inMilliseconds - key) * 30 / 1000;
  return Duration(microseconds: ((65 + 1.5 * frames) * 1000 * k).round());
};

Future<PlayerHarness> _open(
  WidgetTester tester, {
  num? a = 8,
  num? b = 24,
  PracticeConfig config = noCountdown,
  Duration Function(Duration)? decode,
}) async {
  final p = await open(
    tester,
    a: a,
    b: b,
    config: config,
    duration: sec(120),
    metronome: ticking,
  );
  p.video.seekDecodeFor = decode ?? _gop5();
  return p;
}

/// 按 [press] 以后，视频放到的第一拍：念的时刻 − 放到的时刻（毫秒）。没念返回 null。
Future<int?> _firstBeatDiff(
  PlayerHarness p,
  Future<void> Function(PlayerHarness p) press, {
  double speed = 1,
  Duration limit = const Duration(seconds: 6),
}) async {
  final clicks0 = p.clicks.length;
  final seeks0 = p.player.seeks.length;
  await press(p);
  Duration? crossAt;
  int? n;
  final end = p.now + limit;
  while (p.now < end && crossAt == null) {
    final t = p.now;
    final from = p.position;
    await p.advance(ms(5), step: ms(5));
    final to = p.position;
    if (!p.player.playing || to <= from || to - from > ms(60)) continue;
    // 跳转之前（还在旧地方放）播过的拍子不算。
    if (p.player.seeks.length == seeks0 && p.player.seeks.isNotEmpty) {
      // 没有发生跳转的操作（例如暂停再继续）也照样算。
    }
    final k = grid120.beatIndexAt(from - const Duration(microseconds: 1));
    final next = grid120.beatTime(k.floor() + 1);
    if (next >= from && next < to) {
      crossAt =
          t +
          Duration(
            microseconds: ((next - from).inMicroseconds / speed).round(),
          );
      n = grid120.at(next).number;
    }
  }
  if (crossAt == null) return null;
  await p.advance(ms(600));
  final heard = p.clicks
      .skip(clicks0)
      .where((c) => _number[c.sound] == n && (c.at - crossAt!).abs() <= ms(400))
      .firstOrNull;
  return heard == null ? null : (heard.at - crossAt).inMilliseconds;
}

/// 停在 A 点直接点播放（不跳转）的差：平时每一遍都有的固定差。
Future<int> _baseline(WidgetTester tester) async {
  final p = await _open(tester);
  final d = await _firstBeatDiff(p, pressPlay);
  expect(d, isNotNull);
  await tester.pumpWidget(const SizedBox());
  await p.advance(ms(500));
  return d!;
}

Future<void> _done(WidgetTester tester, PlayerHarness p) async {
  await tester.pumpWidget(const SizedBox());
  await p.advance(sec(3));
}

int _resumeEstimate() =>
    StartLatencyTracker.instance.estimate(StartKind.resume).inMilliseconds;

void main() {
  group('AC-1 跳到别处马上开始：每次第一拍都 ≤ 20ms', () {
    for (final (name, k) in [('正常', 1.0), ('慢一倍', 2.0)]) {
      testWidgets('⟲ 从头再来 4 次（解码$name）', (tester) async {
        final base = await _baseline(tester);
        final p = await _open(tester, decode: _gop5(k: k));
        await pressPlay(p);
        for (var i = 0; i < 4; i++) {
          await p.advanceUntil(() => p.position >= sec(10.3));
          final d = await _firstBeatDiff(p, (p) => p.tapTooltip('从 A 点重来'));
          // ignore: avoid_print
          print('⟲ 第 ${i + 1} 次（解码$name）：差 ${d! - base}ms');
          expect((d - base).abs(), lessThanOrEqualTo(20));
        }
        await _done(tester, p);
      });
    }

    testWidgets('固定 600ms 的解码：⟲ 4 次', (tester) async {
      final base = await _baseline(tester);
      final p = await _open(tester, decode: (_) => ms(600));
      await pressPlay(p);
      for (var i = 0; i < 4; i++) {
        await p.advanceUntil(() => p.position >= sec(10.3));
        final d = await _firstBeatDiff(p, (p) => p.tapTooltip('从 A 点重来'));
        expect(
          (d! - base).abs(),
          lessThanOrEqualTo(20),
          reason: '第 ${i + 1} 次',
        );
      }
      await _done(tester, p);
    });

    testWidgets('换段（下一段、上一段）4 次', (tester) async {
      final base = await _baseline(tester);
      // 两个八拍一段：按钮叫"下一段"（一个八拍时叫"下一个八拍"）。
      final p = await _open(tester, a: 8, b: 16);
      await pressPlay(p);
      for (final dir in ['下一段', '下一段', '上一段', '下一段']) {
        await p.advance(ms(1300));
        final d = await _firstBeatDiff(p, (p) => p.tapText(dir));
        // ignore: avoid_print
        print('换段 $dir：差 ${d! - base}ms');
        expect((d - base).abs(), lessThanOrEqualTo(20), reason: dir);
      }
      await _done(tester, p);
    });

    testWidgets('自由播放（没设 A、B）点"从头播放" 4 次', (tester) async {
      final base = await _baseline(tester);
      final p = await _open(tester, a: null, b: null);
      await pressPlay(p);
      for (var i = 0; i < 4; i++) {
        await p.advanceUntil(() => p.position >= sec(3.3));
        final d = await _firstBeatDiff(p, (p) => p.tapTooltip('从头播放'));
        expect(
          (d! - base).abs(),
          lessThanOrEqualTo(20),
          reason: '第 ${i + 1} 次',
        );
      }
      await _done(tester, p);
    });

    testWidgets('停着改成 0.5× 马上开始（BUG-07 剩下的情况）', (tester) async {
      final base = await _baseline(tester);
      final p = await _open(tester);
      await p.engine.setSpeed(0.5);
      final d = await _firstBeatDiff(p, pressPlay, speed: 0.5);
      // ignore: avoid_print
      print('停着改 0.5× 马上开始：差 ${d! - base}ms');
      expect((d - base).abs(), lessThanOrEqualTo(20));
      await _done(tester, p);
    });
  });

  testWidgets('AC-2 点过几次 ⟲ 以后，暂停再继续：不多等，第一拍 ≤ 20ms', (tester) async {
    final p0 = await _open(tester);
    await pressPlay(p0);
    await p0.advanceUntil(() => p0.position >= sec(9.3));
    await pressPlay(p0); // 暂停
    await p0.advance(ms(500));
    final base = await _firstBeatDiff(p0, pressPlay);
    await _done(tester, p0);

    final p = await _open(tester);
    await pressPlay(p);
    for (var i = 0; i < 3; i++) {
      await p.advanceUntil(() => p.position >= sec(10.3));
      await p.tapTooltip('从 A 点重来');
      await p.advance(ms(1500));
    }
    await p.advanceUntil(() => p.position >= sec(9.3));
    await pressPlay(p); // 暂停
    await p.advance(ms(500));
    final seeks = p.player.seeks.length;
    final d = await _firstBeatDiff(p, pressPlay);
    expect(p.player.seeks.length, seeks, reason: '暂停再继续不该跳');
    // ignore: avoid_print
    print('暂停再继续：差 ${d! - base!}ms');
    expect((d - base).abs(), lessThanOrEqualTo(20));
    await _done(tester, p);
  });

  testWidgets('AC-3 播放中退、进各 3 次（离关键帧远近不同）：第一拍 ≤ 20ms，不漏不重，遍数不变', (
    tester,
  ) async {
    final base = await _baseline(tester);
    final p = await _open(tester, a: 8, b: 40);
    await pressPlay(p);
    await p.advanceUntil(() => p.position >= sec(21));
    final loop = p.engine.loopIndex;
    for (final tip in ['退一个八拍', '进一个八拍', '退一个八拍', '进一个八拍', '退一个八拍', '进一个八拍']) {
      final d = await _firstBeatDiff(p, (p) => p.tapTooltip(tip));
      // ignore: avoid_print
      print('$tip：差 ${d! - base}ms，到 ${p.position}');
      expect((d - base).abs(), lessThanOrEqualTo(20), reason: tip);
      expect(p.engine.phase, PracticePhase.playing);
      await p.advance(ms(700));
    }
    expect(p.engine.loopIndex, loop, reason: '遍数不变');
    await _done(tester, p);
  });

  testWidgets('AC-4 按任意顺序点 ⟲、换段、退、进 10 次：起播延迟的估计变化 ≤ 20ms', (tester) async {
    final p = await _open(tester, a: 8, b: 24);
    await pressPlay(p);
    await p.advance(sec(2));
    final before = _resumeEstimate();
    for (final what in [
      '从 A 点重来',
      '退一个八拍',
      '下一段',
      '进一个八拍',
      '从 A 点重来',
      '上一段',
      '退一个八拍',
      '进一个八拍',
      '从 A 点重来',
      '下一段',
    ]) {
      if (what.endsWith('段')) {
        await p.tapText(what);
      } else {
        await p.tapTooltip(what);
      }
      await p.advance(ms(1600));
    }
    final after = _resumeEstimate();
    // ignore: avoid_print
    print('点了 10 次：起播估计 $before → $after ms');
    expect((after - before).abs(), lessThanOrEqualTo(20));
    await _done(tester, p);
  });

  testWidgets('AC-5 播放器一直跳不好：2 秒后照常开始，不卡住，这次不记', (tester) async {
    final p = await _open(tester);
    await pressPlay(p);
    await p.advanceUntil(() => p.position >= sec(10.3));
    // 从这里起每次跳转都要解码 10 秒。
    p.video.seekDecodeFor = (_) => sec(10);
    final samples = StartLatencyTracker.instance.model
        .samples(StartLatencyTracker.instance.output, StartKind.resume)
        .length;
    final t0 = p.now;
    await p.tapTooltip('从 A 点重来');
    await p.advanceUntil(() => !p.player.playing, timeout: sec(1));
    await p.advanceUntil(() => p.player.playing, timeout: sec(4));
    final waited = p.now - t0;
    // ignore: avoid_print
    print('一直跳不好：等了 ${waited.inMilliseconds}ms 后照常开始');
    expect(waited, greaterThanOrEqualTo(sec(2)));
    expect(waited, lessThan(sec(2) + ms(600)));
    expect(p.engine.phase, PracticePhase.playing);
    await p.advance(sec(11)); // 视频走起来，这次不该记
    expect(
      StartLatencyTracker.instance.model
          .samples(StartLatencyTracker.instance.output, StartKind.resume)
          .length,
      samples,
    );
    await _done(tester, p);
  });

  group('AC-6 等跳好的时候用户又点了别的：没有多余的声音，不会自己播起来', () {
    testWidgets('点了暂停', (tester) async {
      final p = await _open(tester, decode: (_) => ms(600));
      await pressPlay(p);
      await p.advance(sec(2));
      await p.tapTooltip('从 A 点重来');
      await p.advance(ms(200)); // 正在等跳好
      await pressPlay(p); // 暂停（这时引擎还是"播放中"的样子）
      final clicks = p.clicks.length;
      await p.advance(sec(2));
      expect(p.player.playing, isFalse, reason: '不该自己播起来');
      expect(p.clicks.length, clicks, reason: '不该出声');
      await _done(tester, p);
    });

    testWidgets('又点了 ⟲：只有最后一次出声', (tester) async {
      final base = await _baseline(tester);
      final p = await _open(tester, decode: (_) => ms(600));
      await pressPlay(p);
      await p.advance(sec(2));
      await p.tapTooltip('从 A 点重来');
      await p.advance(ms(200));
      final d = await _firstBeatDiff(p, (p) => p.tapTooltip('从 A 点重来'));
      expect((d! - base).abs(), lessThanOrEqualTo(20));
      final ones = p.clicks.where((c) => _number[c.sound] == 1).length;
      expect(ones, lessThanOrEqualTo(2), reason: '第一次的"一"不该念');
      await _done(tester, p);
    });
  });

  testWidgets('AC-7 没练过的一段，开始前停着跳过一次：第一次循环跳回 ≤ 20ms', (tester) async {
    final base = await _baseline(tester);
    // A=13：离前一个关键帧 3 秒，跳过去要 200ms（不借用起播的 100ms 估计）。
    final p = await _open(tester, a: 13, b: 17);
    // BUG-09 2.3：解码完还要一个起播延迟才出声，第一次跳回的估计 = 停着量的 + 起播的。
    p.video.seekThenStart = true;
    // 停着拖到别处，再点播放：开始前停着跳回 A 点一次，量出要多久（刚打开时那一跳不算）。
    await dragTo(p, 30);
    await p.advance(ms(500));
    await pressPlay(p);
    await p.advance(sec(1));
    final seg = StartLatencyModel.segmentOf(
      StartLatencyModel.videoId(p.videoKey),
      sec(13),
    );
    // ignore: avoid_print
    print(
      '停着跳到 A 点量到：${StartLatencyTracker.instance.model.probes(StartLatencyTracker.instance.output, seg)}ms',
    );
    // 第一次跳回 A（用停着量到的估计）、第二次（已经有真正的跳回样本）：看 A 点那一拍。
    Future<int> jumpDiff() async {
      final loop = p.engine.loopIndex;
      final d = await _firstBeatDiff(p, (p) async {
        await p.advanceUntil(() => p.engine.loopIndex > loop, timeout: sec(8));
      });
      return d!;
    }

    final first = await jumpDiff();
    final second = await jumpDiff();
    final third = await jumpDiff();
    // ignore: avoid_print
    print(
      '循环跳回：第一次 ${first - base}、第二次 ${second - base}、第三次 ${third - base}ms',
    );
    // 第一次跳回和学会以后的跳回一样准（跳回本身和"停在 A 点点播放"有固定的差，见 BUG-03）。
    expect((first - third).abs(), lessThanOrEqualTo(20));
    await _done(tester, p);
  });

  testWidgets('UT-16 暂停时改成 0.75×，马上点继续：第一拍和"暂停再继续、速度没变"一样准', (tester) async {
    Future<int> pauseResume(double? next) async {
      final p = await _open(tester);
      // BUG-09 第三版 2.6：播着暂停再继续单独记一份（没有样本时用 0）。假播放器暂停以后不多放，
      // 接着播和起播一样要 playLatency：当作已经学过了，基准才准。
      for (var i = 0; i < 3; i++) {
        StartLatencyTracker.instance.record(
          StartKind.cont,
          p.video.playLatency,
        );
      }
      await pressPlay(p);
      await p.advanceUntil(() => p.position >= sec(9.3));
      await pressPlay(p); // 暂停
      await p.advance(ms(300));
      // 停着改速度要跳一次（BUG-07），马上继续就要等它跳好。
      if (next != null) await p.engine.setSpeed(next);
      final d = await _firstBeatDiff(p, pressPlay, speed: next ?? 1);
      await _done(tester, p);
      return d!;
    }

    final base = await pauseResume(null);
    final d = await pauseResume(0.75);
    // ignore: avoid_print
    print('暂停改 0.75× 马上继续：差 ${d - base}ms');
    expect((d - base).abs(), lessThanOrEqualTo(20));
  });

  testWidgets('UT-12 刚打开视频时那一跳不当估计；本来就停在 A 点点播放不跳也不量', (tester) async {
    final p = await _open(tester, a: 13, b: 17);
    await p.advance(ms(800));
    final seg = StartLatencyModel.segmentOf(
      StartLatencyModel.videoId(p.videoKey),
      sec(13),
    );
    List<int> probes() => StartLatencyTracker.instance.model.probes(
      StartLatencyTracker.instance.output,
      seg,
    );
    expect(probes(), isEmpty, reason: '打开时跳到 A 点那一下不算');
    final seeks = p.player.seeks.length;
    final t0 = p.now;
    await pressPlay(p);
    await p.advanceUntil(() => p.player.playing, timeout: sec(2));
    // ignore: avoid_print
    print('停在 A 点点播放：${(p.now - t0).inMilliseconds}ms 后发播放命令');
    expect(p.now - t0, lessThanOrEqualTo(ms(400)), reason: '不该多等');
    expect(probes(), isEmpty, reason: '没有真的跳，不量');
    expect(p.player.seeks.length - seeks, lessThanOrEqualTo(1));
    await _done(tester, p);
  });

  group('第一次验收（8c077d8）补：同一毫秒的跳转不量，倒计时里真的跳一次来量', () {
    List<int> probes(PlayerHarness p, num a) =>
        StartLatencyTracker.instance.model.probes(
          StartLatencyTracker.instance.output,
          StartLatencyModel.segmentOf(
            StartLatencyModel.videoId(p.videoKey),
            sec(a),
          ),
        );

    testWidgets('打开就停在 A 点、按秒倒计时后开始：倒计时里量到真的 200ms，第一次跳回和以后一样准', (
      tester,
    ) async {
      final p = await _open(
        tester,
        a: 13,
        b: 17,
        // BUG-09 第三版：原来每遍都倒计时，从来没有直接跳回过。改成只在第一遍倒计时，
        // 解码完还要一个起播延迟才出声（第一次跳回的估计 = 停着量的 + 起播的）。
        config: const PracticeConfig(
          countdownType: CountdownType.seconds,
          countdownSeconds: 3,
          countdownTrigger: CountdownTrigger.firstLoopOnly,
        ),
      );
      p.video.seekThenStart = true;
      await p.advance(ms(500));
      await pressPlay(p);
      await p.advanceUntil(
        () => p.engine.phase == PracticePhase.playing,
        timeout: sec(6),
      );
      // ignore: avoid_print
      print('倒计时里量到：${probes(p, 13)}ms');
      expect(probes(p, 13), hasLength(1));
      expect((probes(p, 13).single - 200).abs(), lessThanOrEqualTo(10));
      Future<int> jumpDiff() async {
        final loop = p.engine.loopIndex;
        final d = await _firstBeatDiff(p, (p) async {
          await p.advanceUntil(
            () => p.engine.loopIndex > loop,
            timeout: sec(12),
          );
        });
        return d!;
      }

      final first = await jumpDiff();
      final second = await jumpDiff();
      final third = await jumpDiff();
      // ignore: avoid_print
      print('倒计时后的循环跳回：$first、$second、$third ms');
      // 真的直接跳回了：记下了跳回的样本。
      expect(
        StartLatencyTracker.instance.model.samples(
          StartLatencyTracker.instance.output,
          StartKind.seek,
        ),
        isNotEmpty,
      );
      expect((first - third).abs(), lessThanOrEqualTo(20));
      await _done(tester, p);
    });

    testWidgets('打开就停在 A 点、不倒计时直接开始：不为了量去跳，也不量', (tester) async {
      final p = await _open(tester, a: 13, b: 17);
      await p.advance(ms(500));
      final seeks = p.player.seeks.length;
      await pressPlay(p);
      await p.advance(sec(1));
      expect(
        p.player.seeks.length - seeks,
        lessThanOrEqualTo(1),
        reason: '不多跳',
      );
      expect(probes(p, 13), isEmpty, reason: '跳的是同一毫秒，不量');
      await _done(tester, p);
    });

    testWidgets('自动跳回刚发出就点 ⟲：跳的是同一毫秒，量到的剩余时间不记', (tester) async {
      final p = await _open(tester, a: 13, b: 15);
      await pressPlay(p);
      await p.advance(sec(1));
      final seeks = p.player.seeks.length;
      await p.advanceUntil(() => p.player.seeks.length > seeks, step: ms(5));
      await p.advance(ms(20), step: ms(5));
      await p.tapTooltip('从 A 点重来');
      await p.advance(sec(1));
      // ignore: avoid_print
      print('跳回途中点 ⟲：量到 ${probes(p, 13)}');
      expect(probes(p, 13).where((v) => v < 150), isEmpty);
      await _done(tester, p);
    });
  });
}
