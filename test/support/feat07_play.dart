// FEAT-07 播放页测试共用的：打开播放页、按钮、位置和状态的检查。

import 'dart:typed_data';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:dance_coach/skin/skin_widgets.dart';
import 'package:dance_coach/store.dart';
import 'package:dance_coach/ui/timeline_bar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'player_harness.dart';

Duration ms(int v) => Duration(milliseconds: v);
Duration sec(num v) => Duration(microseconds: (v * 1e6).round());

const grid120 = BeatGrid(bpm: 120); // 每个八拍 4 秒，第 3 个八拍是 8～12 秒
const noCountdown = PracticeConfig(countdownType: CountdownType.off);
const countdown3 = PracticeConfig(countdownSeconds: 3);

/// 校准提示会顶掉别的提示，当作已经提示过。
const quiet = MetronomeSettings(promptedOutputs: {'speaker'});
const ticking = MetronomeSettings(enabled: true, promptedOutputs: {'speaker'});

/// 开着节拍器，连着蓝牙耳机，声音提前量是 [leadMs]（用 [useBluetooth] 连上）。
MetronomeSettings bluetoothTicking(int leadMs) => MetronomeSettings(
  enabled: true,
  promptedOutputs: const {'speaker', 'bluetooth'},
  outputLeads: {'pool:bluetooth': leadMs},
);

/// 连上蓝牙耳机。
void useBluetooth(PlayerHarness p) {
  p.audioOutput = AudioOutput.bluetooth;
  StartLatencyTracker.instance.setOutput(AudioOutput.bluetooth);
}

/// 真机上一个命令大约要这么久才做完。
const slow = Duration(milliseconds: 45);

Future<PlayerHarness> open(
  WidgetTester tester, {
  num? a,
  num? b,
  PracticeConfig config = noCountdown,
  bool loop = true,
  BeatGrid? grid = grid120,
  Duration duration = const Duration(seconds: 60),
  MetronomeSettings metronome = quiet,
  Size size = PhoneSize.normal,
  double textScale = 1,
  Duration latency = Duration.zero,
  Future<Uint8List?> Function()? decodeAudio,
}) async {
  final p = await pumpPlayer(
    tester,
    size: size,
    textScale: textScale,
    duration: duration,
    metronome: metronome,
    decodeAudio: decodeAudio,
    state: PracticeState(
      a: a == null ? null : sec(a),
      b: b == null ? null : sec(b),
      config: config,
      loopEnabled: loop,
      beatGrid: grid,
      beatDetected: grid == null ? 'silent' : null,
    ),
  );
  p.video.commandLatency = latency;
  return p;
}

/// 提示条。
final noticeCard = find.byKey(const ValueKey('notice-card'));

/// 提示条上的“撤销”。
final undoButton = find.descendant(of: noticeCard, matching: find.text('撤销'));

/// 提示条上现在的话，没有提示时为 null。
String? noticeOf(WidgetTester tester) => noticeCard.evaluate().isEmpty
    ? null
    : tester
          .widget<Text>(
            find.descendant(of: noticeCard, matching: find.byType(Text)).first,
          )
          .data;

Future<void> pressPlay(PlayerHarness p) => p.tap(find.byType(SkinPlayButton));

/// 拖时间轴到 [seconds]。
Future<void> dragTo(PlayerHarness p, num seconds) async {
  p.tester.widget<TimelineBar>(find.byType(TimelineBar)).onSeek(sec(seconds));
  await p.advance(ms(100));
}

/// 开始练，播到 [seconds] 为止。
Future<void> playTo(PlayerHarness p, num seconds, {int loop = 0}) async {
  if (p.engine.phase != PracticePhase.playing) await pressPlay(p);
  await p.advanceUntil(
    () =>
        p.engine.phase == PracticePhase.playing &&
        p.engine.loopIndex >= loop &&
        p.position >= sec(seconds),
  );
}

/// 刚跳到 [seconds]：最多往后走了 [within] 毫秒。
void expectAt(PlayerHarness p, num seconds, {int within = 100}) => expect(
  (p.position - sec(seconds)).inMilliseconds,
  inInclusiveRange(-1, within),
  reason: '应该在 $seconds 秒，实际在 ${p.position}',
);

void expectRange(PlayerHarness p, num a, num b) {
  expect(p.engine.a, sec(a));
  expect(p.engine.b, sec(b));
}

/// 从新的 A 开始练，是第 1 遍。
void expectFromStart(PlayerHarness p, num a, num b, {int within = 100}) {
  expectRange(p, a, b);
  expect(p.engine.phase, PracticePhase.playing);
  expect(p.engine.loopIndex, 1);
  expectAt(p, a, within: within);
}

/// 停在 [seconds]，过一会儿也不会自己播起来。
Future<void> expectParked(PlayerHarness p, num seconds) async {
  await p.advance(ms(200));
  for (var i = 0; i < 2; i++) {
    expect(
      p.engine.phase,
      isIn([PracticePhase.idle, PracticePhase.paused, PracticePhase.finished]),
    );
    expect(p.player.playing, isFalse);
    expect(p.position, sec(seconds));
    expect(p.engine.position.value, sec(seconds));
    await p.advance(ms(1000));
  }
}

/// 一直练到停下，返回练过第几遍，例如 [1, 2]。
Future<List<int>> practiseToEnd(PlayerHarness p) async {
  final seen = <int>[];
  await p.advanceUntil(() {
    final e = p.engine;
    if (e.phase == PracticePhase.playing && seen.lastOrNull != e.loopIndex) {
      seen.add(e.loopIndex);
    }
    return e.phase == PracticePhase.finished;
  });
  return seen;
}
