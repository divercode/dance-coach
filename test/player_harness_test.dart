// 播放页测试底座自己的测试（BUG-06 2.9）：真正的 PlayerScreen 能打开、能播、能循环。
import 'dart:ui' show Size;

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/player_harness.dart';

Duration ms(int v) => Duration(milliseconds: v);
Duration s(int v) => Duration(seconds: v);

const noCountdown = PracticeConfig(countdownType: CountdownType.off);

void main() {
  testWidgets('打开、播放、暂停：位置跟着假时钟走', (tester) async {
    final p = await pumpPlayer(tester);
    expect(p.engine.player.duration, s(60));
    expect(p.engine.phase, PracticePhase.idle);

    await p.tapTooltip('播放');
    await p.advance(s(2));
    expect(p.engine.phase, PracticePhase.playing);
    expect(p.position, greaterThan(ms(1700)));
    expect(p.position, lessThan(ms(2100)));
    expect((p.engine.positionNow - p.position).abs(), lessThan(ms(60)));

    await p.tapTooltip('暂停');
    final at = p.position;
    await p.advance(s(1));
    expect(p.position, at);
  });

  testWidgets('恢复保存的 A、B 和设置，播到 B 跳回 A', (tester) async {
    final p = await pumpPlayer(
      tester,
      state: PracticeState(
        a: s(10),
        b: s(12),
        config: noCountdown,
        beatDetected: 'silent',
      ),
    );
    expect((p.engine.a, p.engine.b), (s(10), s(12)));

    await p.tapTooltip('播放');
    await p.advance(s(5));
    expect(p.engine.loopIndex, greaterThanOrEqualTo(2));
    expect(p.position, greaterThanOrEqualTo(s(10)));
    expect(p.position, lessThan(ms(12300)));
  });

  testWidgets('横屏、大字体、横屏视频，进出全屏', (tester) async {
    final p = await pumpPlayer(
      tester,
      size: PhoneSize.normal.flipped,
      textScale: 1.3,
      videoSize: const Size(1920, 1080),
    );
    await p.enterFullscreen();
    expect(
      p.systemCalls.map((c) => c.method),
      contains('SystemChrome.setPreferredOrientations'),
    );
    await p.exitFullscreen();
    expect(find.byTooltip('全屏'), findsOneWidget);
  });

  testWidgets('有节拍网格、节拍器开着：每一拍都有声音', (tester) async {
    final p = await pumpPlayer(
      tester,
      state: const PracticeState(
        config: noCountdown,
        beatGrid: BeatGrid(bpm: 120),
      ),
      metronome: const MetronomeSettings(
        enabled: true,
        promptedOutputs: {'speaker'},
      ),
    );
    await p.tapTooltip('播放');
    await p.advance(s(3));
    expect(p.clicks.length, inInclusiveRange(4, 7));
  });

  testWidgets('新视频：没有声音轨道时识别不出节拍，状态和默认设置 1 秒后保存', (tester) async {
    final p = await pumpPlayer(tester, state: null);
    expect(await p.savedState(), isNull);
    await p.advance(s(3));
    expect(
      p.nativeCalls.map((c) => c.method),
      contains('decodeAudio'),
    );
    expect((await p.savedState())?.beatDetected, 'silent');
    expect(await p.savedDefaults(), isNotNull);
  });

  testWidgets('没有上次的视频：停在空状态', (tester) async {
    final p = await pumpPlayer(tester, withVideo: false);
    expect(p.engineOrNull, isNull);
  });
}
