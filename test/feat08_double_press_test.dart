// FEAT-08 只有一个键的自拍器连按两下 = 从头再来：跑真正的 PlayerScreen（AC-2）。
//
// 第一下已经当播放 / 暂停做了，第二下不管第一下之前在干什么，都要回到 A 从第 1 遍开始练。

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/feat08_remote.dart';
import 'support/player_harness.dart';

/// 第一下按下去之前在干什么。[countdown]：这种情况只有设了倒计时才有。
typedef _Before = ({
  String name,
  PracticeConfig Function(PracticeConfig config) config,
  Future<void> Function(PlayerHarness p) go,
  bool countdown,
});

PracticeConfig _same(PracticeConfig c) => c;

final List<_Before> _befores = [
  (name: '刚打开', config: _same, go: (p) async {}, countdown: false),
  (
    name: '停着，时间轴拖到别处',
    config: _same,
    go: (p) => dragTo(p, 30),
    countdown: false,
  ),
  (
    name: '播到一半',
    config: _same,
    go: (p) => playTo(p, 10),
    countdown: false,
  ),
  (
    name: '练到第 2 遍，马上到 B',
    config: (c) => c.copyWith(countdownTrigger: CountdownTrigger.firstLoopOnly),
    go: (p) async {
      await playTo(p, 8, loop: 2);
      await p.advance(ms(500)); // 等画面真的跳回 A
      await playTo(p, 11.8);
      expect(p.engine.loopIndex, 2);
    },
    countdown: false,
  ),
  (
    name: '暂停着',
    config: _same,
    go: (p) async {
      await playTo(p, 10);
      await pressPlay(p);
      await p.advance(ms(600));
      expect(p.engine.phase, PracticePhase.paused);
    },
    countdown: false,
  ),
  (
    name: '倒计时刚开始',
    config: _same,
    go: (p) async {
      await pressPlay(p);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.countdown);
      await p.advance(ms(200));
    },
    countdown: true,
  ),
  (
    name: '倒计时快数完，视频可能已经提前起播',
    config: _same,
    go: (p) async {
      await pressPlay(p);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.countdown);
      await p.advance(ms(2920));
      expect(p.engine.phase, PracticePhase.countdown);
    },
    countdown: true,
  ),
  (
    name: '休息中',
    config: (c) => c.copyWith(restSeconds: 2),
    go: (p) async {
      await pressPlay(p);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.resting);
      await p.advance(ms(700));
    },
    countdown: false,
  ),
  (
    name: '练完了',
    config: (c) => c.copyWith(repeatCount: 1),
    go: (p) async {
      await pressPlay(p);
      await p.advanceUntil(() => p.engine.phase == PracticePhase.finished);
      await p.advance(ms(500));
    },
    countdown: false,
  ),
];

void main() {
  /// 第二下按下去以后：回到 A，按设置倒计时，从第 1 遍开始练，画面真的在走。
  Future<void> expectRestarted(Remote r, num a, num b) async {
    final p = r.p;
    final at = p.now;
    expect(r.flash, '从头再来');
    if (p.engine.config.countdownType != CountdownType.off) {
      await p.advance(ms(250));
      expect(p.engine.phase, PracticePhase.countdown);
      expect(p.engine.loopIndex, 1);
      expect(p.player.playing, isFalse, reason: '倒计时的时候画面停着');
      // BUG-08 2.4：这一段还没有跳回的估计时，倒计时里会跳到 A 点后面 50ms 再跳回来量一次，
      // 命令慢时这一刻可能正停在 A + 50ms（画面停着，看不出来）。
      expect((p.position - sec(a)).inMilliseconds, inInclusiveRange(0, 60));
      await p.advanceUntil(() => p.engine.phase == PracticePhase.playing);
      expect(
        (p.now - at).inMilliseconds,
        inInclusiveRange(2900, 3400),
        reason: '倒计时从头数',
      );
    } else {
      await p.advance(ms(250));
    }
    expectFromStart(p, a, b, within: 200);
    await p.advance(ms(1500));
    expect(p.engine.phase, PracticePhase.playing);
    expect(p.engine.loopIndex, 1);
    expect(p.player.playing, isTrue);
    expect(p.position, greaterThan(sec(a + 1.2)), reason: '画面没有卡住');
  }

  for (final (timing, base) in [('没有倒计时', noCountdown), ('倒计时 3 秒', countdown3)]) {
    group('$timing，连按两下从 A 开始练，第一下之前', () {
      for (final before in _befores) {
        if (before.countdown && base.countdownType == CountdownType.off) {
          continue;
        }
        testWidgets(before.name, (tester) async {
          for (final (latency, gap) in [
            (Duration.zero, 300),
            (slow, 100),
            (slow, 300),
            (slow, 440),
          ]) {
            final r = await openRemote(
              tester,
              a: 8,
              b: 12,
              config: before.config(base),
              latency: latency,
            );
            await before.go(r.p);
            await r.doubleTap(gap: ms(gap));
            await expectRestarted(r, 8, 12);
            // 之后照常一遍一遍练。
            if (r.p.engine.config.repeatCount == 0) {
              await r.p.advanceUntil(() => r.p.engine.loopIndex == 2);
            }
            await tester.pumpWidget(const SizedBox());
            await r.p.advance(ms(300));
          }
        });
      }

      testWidgets('分解练习等下一步：从第 1 步开始', (tester) async {
        final r = await openRemote(
          tester,
          a: 8,
          b: 16,
          config: base.copyWith(
            drillMode: DrillMode.each,
            countdownTrigger: CountdownTrigger.firstLoopOnly,
          ),
        );
        final p = r.p;
        await pressPlay(p);
        await p.advance(ms(300));
        await r.press(LogicalKeyboardKey.pageDown);
        await p.advanceUntil(() => p.engine.waitingNextStep);
        expect(p.engine.drillStepIndex, 1);
        await r.p.advance(ms(500));
        await r.doubleTap();
        await expectRestarted(r, 8, 16);
        expect(p.engine.drillStepIndex, 0);
      });
    });
  }

  testWidgets('没有 A、B：从视频开头播', (tester) async {
    for (final playing in [false, true]) {
      final r = await openRemote(tester);
      await playTo(r.p, 10);
      if (!playing) await pressPlay(r.p);
      await r.p.advance(ms(500));
      await r.doubleTap();
      await r.p.advance(ms(250));
      expect(r.p.engine.phase, PracticePhase.playing);
      expectAt(r.p, 0, within: 200);
      await r.p.advance(ms(1000));
      expect(r.p.position, greaterThan(ms(900)));
      await tester.pumpWidget(const SizedBox());
      await r.p.advance(ms(300));
    }
  });

  testWidgets('隔 460ms 再按不算连按：暂停、继续', (tester) async {
    final r = await openRemote(tester, a: 8, b: 12);
    await playTo(r.p, 10);
    await r.native(24);
    await r.p.advance(ms(100));
    expect(r.p.engine.phase, PracticePhase.paused);
    final at = r.p.position;
    await r.p.advance(ms(360));
    await r.native(24);
    expect(r.flash, '播放');
    await r.p.advance(ms(100));
    expect(r.p.engine.phase, PracticePhase.playing);
    expect(r.p.position, greaterThanOrEqualTo(at));
  });

  testWidgets('连按三下、四下：多按的不算，还是从头再来', (tester) async {
    final r = await openRemote(tester, a: 8, b: 12);
    await playTo(r.p, 10);
    await r.doubleTap(gap: ms(200));
    for (var i = 0; i < 2; i++) {
      await r.p.advance(ms(200));
      await r.native(24);
    }
    await r.p.advance(ms(300));
    expect(r.p.engine.phase, PracticePhase.playing);
    expect(r.p.engine.loopIndex, 1);
    expectAt(r.p, 8, within: 800);
  });

  testWidgets('按一下同时发音量加和回车的自拍器：按一下只算一次，连按两下是从头再来', (tester) async {
    final r = await openRemote(tester, a: 8, b: 12);
    Future<void> both() async {
      await r.native(24);
      await r.p.advance(ms(30), step: ms(10));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
    }

    await playTo(r.p, 10);
    await both();
    await r.p.advance(ms(1000));
    expect(r.p.engine.phase, PracticePhase.paused);
    await both();
    await r.p.advance(ms(250));
    await both();
    await expectRestarted(r, 8, 12);
  });

  testWidgets('开着节拍器：重来以后“1、2、3……”每个正好念一次', (tester) async {
    final numbers = {
      for (var n = 1; n <= 8; n++)
        for (final level in ClickLevel.values)
          ClickSound.indexFor(MetronomeSound.voice, n, level): n,
    };
    for (final before in _befores) {
      if (before.countdown) continue;
      for (final gap in [100, 300, 440]) {
        final r = await openRemote(
          tester,
          a: 8,
          b: 12,
          config: before.config(noCountdown),
          metronome: ticking,
        );
        final p = r.p;
        await before.go(p);
        await r.native(24);
        await p.advance(ms(gap));
        final heard = p.clicks.length; // 第二下以前念出去的收不回来
        await r.native(24);
        await p.advanceUntil(
          () => p.position >= sec(9.6) && p.position < sec(9.8),
        );
        expect(
          [for (final c in p.clicks.skip(heard)) numbers[c.sound]],
          [1, 2, 3, 4],
          reason: '${before.name}，隔 $gap 毫秒',
        );
        await tester.pumpWidget(const SizedBox());
        await p.advance(ms(300));
      }
    }
  });
}
