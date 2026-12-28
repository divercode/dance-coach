// BUG-08 验收（8c077d8）补的：等视频跳好的 0.1～0.3 秒里用户又点了别的（产品经理的检查，改成了用例）。
//
// 只有会决定"放不放、从哪里放"的命令（播放键、⟲、换段、上一步 / 下一步、退 / 进、停止）
// 才让这次开始作废；改速度、拖时间轴这类照常开始。点了开始按钮马上变成暂停；作废时不出声。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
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

/// A 离关键帧 3 秒：跳过去要 200ms。
Future<PlayerHarness> openIt(
  WidgetTester tester, {
  Duration Function(Duration)? decode,
}) async {
  final p = await open(
    tester,
    a: 13,
    b: 21,
    config: noCountdown,
    duration: sec(120),
    metronome: ticking,
  );
  p.video.seekDecodeFor = decode ?? gop5;
  return p;
}

String st(PlayerHarness p) =>
    '引擎 ${p.engine.phase.name}，播放器${p.player.playing ? "在放" : "停着"}，位置 ${p.position.inMilliseconds}';

Future<void> done(WidgetTester tester, PlayerHarness p) async {
  await tester.pumpWidget(const SizedBox());
  await p.advance(sec(3));
}

/// 停着、位置不在 A：点播放要先跳。
Future<void> parkAway(PlayerHarness p) async {
  await dragTo(p, 33);
  await p.advance(ms(600));
}

void say(String s) => debugPrint('BUG-08| $s');

void main() {
  for (final gap in [40, 100, 180]) {
    testWidgets('A1 停着点播放，${gap}ms 后点速度', (tester) async {
      final p = await openIt(tester);
      await parkAway(p);
      await pressPlay(p);
      await p.advance(ms(gap), step: ms(5));
      final before = st(p);
      p.engine.setSpeed(0.75);
      await p.advance(sec(2));
      say('A1 停着点播放，$gap ms 后改 0.75×：改之前 [$before]；2 秒后 [${st(p)}]');
      expect(p.engine.phase, PracticePhase.playing, reason: '改速度不该让开始作废');
      expect(p.player.playing, isTrue);
      expect(p.player.speeds, contains(0.75), reason: "速度也改了");
      await done(tester, p);
    });

    testWidgets('A2 停着点播放，${gap}ms 后又点播放键', (tester) async {
      final p = await openIt(tester);
      await parkAway(p);
      await pressPlay(p);
      await p.advance(ms(gap), step: ms(5));
      final before = st(p);
      await pressPlay(p);
      await p.advance(sec(2));
      say('A2 停着点播放，$gap ms 后又点播放键：点之前 [$before]；2 秒后 [${st(p)}]');
      expect(p.player.playing, isFalse, reason: '第二下是停下');
      expect(p.engine.phase, isNot(PracticePhase.playing));
      await done(tester, p);
    });

    testWidgets('A3 播放中点从头再来，${gap}ms 后点速度', (tester) async {
      final p = await openIt(tester);
      await pressPlay(p);
      await p.advanceUntil(() => p.position >= sec(16));
      final n0 = p.clicks.length;
      final t0 = p.now;
      await p.tapTooltip('从 A 点重来');
      await p.advance(ms(gap), step: ms(5));
      p.engine.setSpeed(0.75);
      await p.advance(sec(3), step: ms(5));
      final c = [
        for (final c in p.clicks.skip(n0))
          '${number[c.sound]}@${(c.at - t0).inMilliseconds}',
      ];
      say('A3 播放中 ⟲，$gap ms 后改 0.75×：念了 ${c.join(" ")}；[${st(p)}]');
      expect(p.engine.phase, PracticePhase.playing);
      expect(p.player.playing, isTrue);
      expect(
        c.where((x) => x.startsWith('1@')).length,
        lessThanOrEqualTo(1),
        reason: '"一"只念一次',
      );
      await done(tester, p);
    });

    testWidgets('A4 播放中退一个八拍，${gap}ms 后点速度', (tester) async {
      final p = await openIt(tester);
      await pressPlay(p);
      await p.advanceUntil(() => p.position >= sec(19));
      final n0 = p.clicks.length;
      final t0 = p.now;
      await p.tapTooltip('退一个八拍');
      await p.advance(ms(gap), step: ms(5));
      p.engine.setSpeed(0.75);
      await p.advance(sec(3), step: ms(5));
      final c = [
        for (final c in p.clicks.skip(n0))
          '${number[c.sound]}@${(c.at - t0).inMilliseconds}',
      ];
      say('A4 播放中退一个八拍，$gap ms 后改 0.75×：念了 ${c.join(" ")}；[${st(p)}]');
      expect(p.engine.phase, PracticePhase.playing, reason: '这一下退不能丢');
      expect(p.player.playing, isTrue);
      expect(p.position, lessThan(sec(19)), reason: '退到了上一个八拍');
      await done(tester, p);
    });
  }

  testWidgets('A5 播放中 ⟲，100ms 后点暂停：中间有没有又放一下', (tester) async {
    final p = await openIt(tester);
    p.video.commandLatency = ms(45);
    p.video.playLatency = ms(10);
    await pressPlay(p);
    await p.advanceUntil(() => p.position >= sec(16));
    await p.tapTooltip('从 A 点重来');
    await p.advance(ms(150), step: ms(5));
    final t0 = p.now;
    await pressPlay(p); // 暂停
    var burst = 0;
    Duration? pausedAt;
    for (var i = 0; i < 400; i++) {
      final a = p.position;
      await p.advance(ms(5), step: ms(5));
      if (p.player.playing && p.position > a) burst += 5;
      if (pausedAt == null && p.engine.phase == PracticePhase.paused) {
        pausedAt = p.now - t0;
      }
    }
    say(
      'A5 播放中 ⟲，150ms 后暂停（命令要 45ms）：点暂停以后视频又走了 $burst ms，${pausedAt?.inMilliseconds} ms 后才算暂停；[${st(p)}]',
    );
    expect(burst, 0, reason: '作废时不能多放一下');
    expect(p.player.playing, isFalse);
    await done(tester, p);
  });

  testWidgets('A6 慢手机（解码 1.5 秒）：⟲ 后点暂停，多久才有反应', (tester) async {
    final p = await openIt(tester, decode: (_) => ms(1500));
    await pressPlay(p);
    await p.advanceUntil(() => p.position >= sec(16));
    await p.tapTooltip('从 A 点重来');
    await p.advance(ms(200), step: ms(5));
    final t0 = p.now;
    await pressPlay(p);
    await p.advanceUntil(
      () => p.engine.phase == PracticePhase.paused,
      step: ms(5),
    );
    say('A6 慢手机：点暂停以后 ${(p.now - t0).inMilliseconds} ms 才变成暂停');
    expect(p.now - t0, lessThanOrEqualTo(ms(100)), reason: '不用等到跳好');
    await done(tester, p);
  });

  testWidgets('A7 暂停着点 ⟲，100ms 后点播放键', (tester) async {
    final p = await openIt(tester);
    await pressPlay(p);
    await p.advanceUntil(() => p.position >= sec(16));
    await pressPlay(p); // 暂停
    await p.advance(ms(600));
    await p.tapTooltip('从 A 点重来');
    await p.advance(ms(100), step: ms(5));
    final before = st(p);
    await pressPlay(p);
    await p.advance(sec(2));
    say('A7 暂停着 ⟲，100 ms 后点播放键：点之前 [$before]；2 秒后 [${st(p)}]');
    expect(p.player.playing, isFalse, reason: '第二下是停下');
    await done(tester, p);
  });

  testWidgets('A8 停着点播放：按钮多久才变成暂停', (tester) async {
    final p = await openIt(tester);
    await parkAway(p);
    final t0 = p.now;
    await pressPlay(p);
    await p.advanceUntil(
      () => find.byIcon(Icons.pause).evaluate().isNotEmpty,
      step: ms(5),
    );
    say('A8 停着点播放：按钮 ${(p.now - t0).inMilliseconds} ms 后变成“暂停”');
    expect(p.now - t0, lessThanOrEqualTo(ms(50)), reason: '点了马上就是暂停按钮');
    await done(tester, p);
  });

  testWidgets('A9 停着点播放，马上拖时间轴', (tester) async {
    final p = await openIt(tester);
    await parkAway(p);
    await pressPlay(p);
    await p.advance(ms(100), step: ms(5));
    p.engine.seek(sec(17));
    await p.advance(sec(2));
    say('A9 停着点播放，100 ms 后拖到 17 秒：2 秒后 [${st(p)}]');
    expect(p.player.playing, isTrue, reason: '拖时间轴不该让开始作废');
    expect(p.position, greaterThan(sec(17)));
    await done(tester, p);
  });
}
