// BUG-09 第三版 UT-15 / AC-11 暂停再继续（2.6）。
// 产品经理验收第二版时写的检查（原样搬进来，原来只打印"判 过 / 不过"，现在不过就失败）。
// 产品经理的一次性检查（只在临时副本里）：暂停再继续。
// 模拟器上量到的（225cd6b，2026-12-29）：倒计时后起播 39～60ms，暂停再继续 −19、−10ms——暂停以后已经交给系统的声音
// 还会放完一小段，播放器报的位置停在暂停那一刻，再播时从放完的地方接着走。两种起播混在一起记，估计会被带偏。
// 先用 patchdrain.dart 给假播放器加上 pauseDrain。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';
import 'support/player_harness.dart';

final Map<int, int> number = {
  for (var n = 1; n <= 8; n++)
    for (final level in ClickLevel.values)
      ClickSound.indexFor(MetronomeSound.voice, n, level): n,
};
const onset = {1: 25, 2: 0, 3: 50, 4: 50, 5: 20, 6: 45, 7: 90, 8: 40};
const first4 = PracticeConfig(
  countdownType: CountdownType.beats,
  countdownBeats: 4,
  countdownTrigger: CountdownTrigger.firstLoopOnly,
);
void say(String s) => debugPrint('PM| $s');
void judge(String name, List<String> wrong) {
  say(
    '判 ${wrong.isEmpty ? "过" : "不过"} $name${wrong.isEmpty ? "" : "：${wrong.join("；")}"}',
  );
  expect(wrong, isEmpty, reason: name);
}

/// 从这次真正走起来起，念的每个字差多少毫秒（正数是晚）。
List<(int, int)> heard(
  PlayerHarness p,
  int n0,
  double speed,
  int lead, {
  int within = 1400,
}) {
  final m = p.player.movedAt;
  if (m == null) return [];
  final at = p.now + m.difference(p.video.clock.now());
  final from = p.player.movedFrom;
  final out = <(int, int)>[];
  for (final x in p.clicks.skip(n0)) {
    final n = number[x.sound];
    if (n == null) continue;
    final t = x.at + ms(onset[n]! + lead) - at;
    if (t < ms(-120) || t > ms(within)) continue;
    final v = from + t * speed;
    final beat = (v - sec(13)).inMicroseconds / 500000;
    out.add((n, ((beat - beat.round()) * 500 / speed).round()));
  }
  return out;
}

void main() {
  for (final (play, drain) in [(57, 0), (57, 35), (57, 70), (250, 200)]) {
    for (final lead in [0, 90]) {
      for (final speed in [1.0, 0.5]) {
        testWidgets('C $play $drain $lead $speed', (tester) async {
          final p = await open(
            tester,
            a: 13,
            b: 29,
            config: first4.copyWith(speed: speed),
            duration: sec(120),
            metronome: ticking.copyWith(soundLeadMs: lead),
          );
          final t = StartLatencyTracker.instance;
          for (var i = 0; i < 8; i++) {
            t.record(StartKind.resume, ms(play));
          }
          p.video
            ..seekDecode = ms(150)
            ..playLatency = ms(play)
            ..seekThenStart = true
            ..earlyReport = ms(65)
            ..earlyFor = ms(100);
          p.video.pauseDrain = ms(drain);
          final wrong = <String>[];
          final rows = <String>[];
          Future<List<(int, int)>> first(String name) async {
            final n0 = p.clicks.length;
            await pressPlay(p);
            await p.advance(ms(300), step: ms(5));
            await p.advanceUntil(
              () =>
                  p.player.movedAt != null &&
                  !p.video.clock.now().isBefore(p.player.movedAt!),
              step: ms(5),
            );
            await p.advance(ms(1500), step: ms(5));
            final h = heard(p, n0, speed, lead);
            rows.add(
              '   $name ${[for (final e in h) "${e.$1}:${e.$2}"].join(" ")}',
            );
            return h;
          }

          final h0 = await first('倒计时后开始');
          for (final e in h0) {
            if (e.$2.abs() > 25) wrong.add('开始"${e.$1}"${e.$2}');
          }
          for (var k = 0; k < 6; k++) {
            await p.advance(ms(300 + 70 * k), step: ms(5));
            await pressPlay(p);
            await p.advance(ms(1000), step: ms(5));
            final h = await first(
              '第${k + 1}次继续 从 ${p.player.position.inMilliseconds}',
            );
            if (h.isEmpty) wrong.add('第${k + 1}次继续一声都没有');
            // 第 1 次继续还没有"接着播"的样本，不算（AC-11：第 2 次继续起）。
            for (final e in h) {
              if (k > 0 && e.$2.abs() > 25) {
                wrong.add('第${k + 1}次继续"${e.$1}"${e.$2}');
              }
            }
          }
          rows.add(
            '   估计 ${t.estimate(StartKind.resume).inMilliseconds} ${t.model.toJson()}',
          );
          // 停下，从头再来（倒计时）。
          await pressPlay(p);
          await p.advance(ms(500), step: ms(5));
          final n0 = p.clicks.length;
          await p.engine.restart();
          await p.advance(ms(200), step: ms(5));
          await p.advanceUntil(
            () =>
                p.player.movedAt != null &&
                !p.video.clock.now().isBefore(p.player.movedAt!),
            step: ms(5),
          );
          await p.advance(ms(1500), step: ms(5));
          final h = heard(p, n0, speed, lead);
          rows.add(
            '   从头再来 ${[for (final e in h) "${e.$1}:${e.$2}"].join(" ")}',
          );
          for (final e in h) {
            if (e.$2.abs() > 25) wrong.add('从头再来"${e.$1}"${e.$2}');
          }
          judge('C 起播 $play 暂停后多放 $drain 提前量 $lead $speed×', wrong);
          rows.forEach(say);
          await tester.pumpWidget(const SizedBox());
          await p.advance(sec(3));
        });
      }
    }
  }
}
