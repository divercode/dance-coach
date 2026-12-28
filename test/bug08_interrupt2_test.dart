// BUG-08 验收（5f903fb）补的：等跳好时"播放中"已经亮了，会不会把第一拍念两遍、会不会卡在"播放中"不放
// （产品经理的检查，改成了用例）。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/player_harness.dart';

final Map<int, int> number = {
  for (var n = 1; n <= 8; n++)
    for (final level in ClickLevel.values)
      ClickSound.indexFor(MetronomeSound.voice, n, level): n,
};

Duration gop5(Duration t) {
  final key = (t.inMilliseconds ~/ 5000) * 5000;
  final frames = (t.inMilliseconds - key) * 30 / 1000;
  return Duration(microseconds: ((65 + 1.5 * frames) * 1000).round());
}

Future<PlayerHarness> openIt(
  WidgetTester tester, {
  num? a = 13,
  num? b = 21,
  Duration Function(Duration)? decode,
  PracticeConfig config = noCountdown,
}) async {
  final p = await open(
    tester,
    a: a,
    b: b,
    config: config,
    duration: sec(120),
    metronome: ticking,
  );
  p.video.seekDecodeFor = decode ?? gop5;
  p.video.playLatency = ms(10);
  return p;
}

String st(PlayerHarness p) =>
    '引擎 ${p.engine.phase.name}，播放器${p.player.playing ? "在放" : "停着"}，位置 ${p.position.inMilliseconds}';

/// 记下每一声时视频真正在哪里：差 = 声音时刻的视频位置和这一拍的位置（毫秒，正数是念晚了）。
Future<String> listen(PlayerHarness p, Duration total) async {
  final n0 = p.clicks.length;
  final t0 = p.now;
  final track = <(Duration, Duration, bool)>[];
  for (var left = total; left > Duration.zero; left -= ms(5)) {
    track.add((p.now, p.position, p.player.playing));
    await p.advance(ms(5), step: ms(5));
  }
  final out = <String>[];
  for (final c in p.clicks.skip(n0)) {
    final at = track.where((e) => (e.$1 - c.at).abs() <= ms(5)).firstOrNull;
    final n = number[c.sound];
    if (at == null) {
      out.add('$n@${(c.at - t0).inMilliseconds}(?)');
      continue;
    }
    final beat = (at.$2.inMilliseconds / 500).round();
    out.add(
      '$n@${(c.at - t0).inMilliseconds}[位置${at.$2.inMilliseconds}${at.$3 ? "" : "停着"} 差${at.$2.inMilliseconds - beat * 500} 该念${beat % 8 + 1}]',
    );
  }
  return out.join(' ');
}

Future<void> done(WidgetTester tester, PlayerHarness p) async {
  await tester.pumpWidget(const SizedBox());
  await p.advance(sec(3));
}

void say(String s) => debugPrint('BUG-08| $s');

/// 同一拍只念一声：[listen] 的结果里，同一个数相隔不到 300ms 的就是念了两遍。
void expectNoDouble(PlayerHarness p, int from, String why) {
  final heard = [
    for (final c in p.clicks.skip(from))
      if (number[c.sound] != null) (n: number[c.sound]!, at: c.at),
  ];
  for (var i = 1; i < heard.length; i++) {
    final a = heard[i - 1], b = heard[i];
    expect(
      a.n == b.n && (b.at - a.at) < ms(300),
      isFalse,
      reason: '$why：${b.n} 念了两遍（隔 ${(b.at - a.at).inMilliseconds}ms）',
    );
  }
}

void main() {
  for (final d in [0, 240, 600, 1500]) {
    testWidgets('B1 暂停改速度马上继续 解码 $d', (tester) async {
      final p = await openIt(tester, decode: d == 0 ? null : (_) => ms(d));
      await pressPlay(p);
      await p.advanceUntil(() => p.position >= sec(15.35), step: ms(5));
      await pressPlay(p);
      await p.advance(ms(800));
      p.engine.setSpeed(0.75);
      await p.advance(ms(20), step: ms(5));
      final n0 = p.clicks.length;
      await pressPlay(p);
      say(
        'B1 暂停在 ${p.position.inMilliseconds}，改 0.75× 马上继续（解码 ${d == 0 ? "按关键帧" : d}）：${await listen(p, sec(2.5))}；[${st(p)}]',
      );
      expectNoDouble(p, n0, '暂停改速度马上继续');
      expect(p.player.playing, isTrue);
      await done(tester, p);
    });
  }

  testWidgets('B2 播放中退，等的时候暂停，再点播放', (tester) async {
    final p = await openIt(tester);
    await pressPlay(p);
    await p.advanceUntil(() => p.position >= sec(19));
    await p.tapTooltip('退一个八拍');
    await p.advance(ms(60), step: ms(5));
    await pressPlay(p);
    final a = st(p);
    await p.advance(ms(700));
    expect(p.player.playing, isFalse, reason: '退后马上暂停：停下');
    final n0 = p.clicks.length;
    await pressPlay(p);
    say('B2 退后马上暂停 [$a]，再播放：${await listen(p, sec(1.5))}；[${st(p)}]');
    expectNoDouble(p, n0, '退后暂停再播放');
    expect(p.player.playing, isTrue);
    await done(tester, p);
  });

  testWidgets('B3 自由播放从头，等的时候切后台', (tester) async {
    final p = await openIt(tester, a: null, b: null, decode: (_) => ms(300));
    await pressPlay(p);
    await p.advanceUntil(() => p.position >= sec(4));
    await p.tapTooltip('从头播放');
    await p.advance(ms(100), step: ms(5));
    final a = st(p);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await p.advance(sec(2));
    say('B3 自由播放从头，等的时候切后台：[$a] → [${st(p)}]，念了 ${p.clicks.length}');
    expect(p.player.playing, isFalse, reason: '切后台不该放');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await p.advance(sec(1));
    say('B3 回到前台 1 秒：[${st(p)}]');
    expect(p.player.playing, isFalse, reason: '回来也不该自己播起来');
    await done(tester, p);
  });

  testWidgets('B4 自由播放从头，等的时候调 playFree（跟拍）', (tester) async {
    final p = await openIt(tester, a: null, b: null, decode: (_) => ms(300));
    await pressPlay(p);
    await p.advanceUntil(() => p.position >= sec(4));
    await p.tapTooltip('从头播放');
    await p.advance(ms(100), step: ms(5));
    final a = st(p);
    p.engine.playFree();
    await p.advance(sec(2));
    say('B4 等的时候 playFree：[$a] → 2 秒后 [${st(p)}]');
    expect(p.player.playing, isTrue, reason: '不能卡在"播放中"不放');
    expect(p.engine.phase, PracticePhase.playing);
    await done(tester, p);
  });

  testWidgets('B5 播到末尾再点播放', (tester) async {
    final p = await openIt(tester, a: null, b: null);
    await dragTo(p, 118.5);
    await p.advance(ms(500));
    await pressPlay(p);
    await p.advanceUntil(
      () => p.engine.phase == PracticePhase.finished,
      timeout: sec(6),
    );
    await p.advance(ms(500));
    final n0 = p.clicks.length;
    await pressPlay(p);
    say('B5 播到末尾再点播放：${await listen(p, sec(1.6))}；[${st(p)}]');
    expect(p.player.playing, isTrue);
    expect(p.position, lessThan(sec(3)), reason: '从头播');
    expectNoDouble(p, n0, '播到末尾再点播放');
    await done(tester, p);
  });

  testWidgets('B6 停着点播放，等的时候关掉循环、改 A', (tester) async {
    final p = await openIt(tester);
    await dragTo(p, 33);
    await p.advance(ms(600));
    await pressPlay(p);
    await p.advance(ms(100), step: ms(5));
    p.engine.setLoopEnabled(false);
    await p.advance(ms(1500));
    say('B6 等的时候关循环：[${st(p)}]，自由 ${!p.engine.practiceMode}');
    expect(p.player.playing, isTrue, reason: '关循环不该让开始作废');
    await done(tester, p);
  });

  testWidgets('B7 分解练习：等的时候点下一步', (tester) async {
    final p = await openIt(
      tester,
      a: 8,
      b: 24,
      config: const PracticeConfig(
        countdownType: CountdownType.off,
        drillMode: DrillMode.each,
      ),
    );
    await pressPlay(p);
    await p.advance(sec(1));
    p.engine.jumpStep(1);
    await p.advance(ms(60), step: ms(5));
    final a = st(p);
    p.engine.jumpStep(1);
    await p.advance(sec(1));
    say('B7 连着两次下一步：[$a] → 第 ${p.engine.drillStepIndex + 1} 步 [${st(p)}]');
    expect(p.engine.drillStepIndex, 2);
    expect(p.player.playing, isTrue);
    p.engine.jumpStep(-5);
    await p.advance(sec(1));
    say('B7 无效的上一步（正在放）：第 ${p.engine.drillStepIndex + 1} 步 [${st(p)}]');
    expect(p.player.playing, isTrue);
    p.engine.restart();
    await p.advance(ms(60), step: ms(5));
    p.engine.jumpStep(-1);
    await p.advance(sec(1));
    say('B7 ⟲ 等的时候点上一步（已经是第一步）：[${st(p)}]');
    expect(p.player.playing, isTrue, reason: '不能卡在"播放中"不放');
    expect(p.engine.phase, PracticePhase.playing);
    await done(tester, p);
  });
}
