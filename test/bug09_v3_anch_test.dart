// BUG-09 第三版 UT-22 / AC-17 刚走起来点回 1.0×，一个数不念两遍（2.7 第 8 条）。
// 产品经理验收第二版时写的检查（原样搬进来，原来只打印"判 过 / 不过"，现在不过就失败）。
// 产品经理的一次性检查（只在临时副本里）：慢速循环，跳回走起来后头 0.2 秒里一下点回 1.0×，一个数不能念两遍（AC-17）。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';

final Map<int, int> number = {
  for (var n = 1; n <= 8; n++)
    for (final level in ClickLevel.values)
      ClickSound.indexFor(MetronomeSound.voice, n, level): n,
};
const first4 = PracticeConfig(
  countdownType: CountdownType.beats,
  countdownBeats: 4,
  countdownTrigger: CountdownTrigger.firstLoopOnly,
);
void say(String s) => debugPrint('PM| $s');

void main() {
  for (final (bpm, lead) in [(120, 200), (170, 0), (140, 100), (120, 0)]) {
    for (final from in [0.25, 0.5]) {
      for (final after in [0, 50, 100, 150]) {
        testWidgets('A $bpm $lead $from $after', (tester) async {
          final beat = 60000 / bpm;
          final grid = BeatGrid(bpm: bpm.toDouble());
          final a = (24 * beat).ceil(), b = (28 * beat).ceil();
          final p = await open(
            tester,
            a: a / 1000,
            b: b / 1000,
            config: first4.copyWith(speed: from),
            duration: sec(120),
            metronome: ticking.copyWith(soundLeadMs: lead),
            grid: grid,
          );
          final t = StartLatencyTracker.instance;
          for (var i = 0; i < 8; i++) {
            t.record(StartKind.resume, ms(64));
            t.record(StartKind.seek, ms(264), a: ms(a));
          }
          p.video
            ..seekDecodeFor = ((_) => ms(200))
            ..playLatency = ms(64)
            ..seekThenStart = true
            ..earlyReport = ms(70)
            ..earlyFor = ms(100)
            ..speedBuffer = ms((500 * from).round());
          await pressPlay(p);
          var jumps = 0;
          DateTime? last;
          var moved = Duration.zero;
          for (var i = 0; i < 20000 && jumps < 3; i++) {
            await p.advance(ms(5), step: ms(5));
            final m = p.player.movedAt;
            if (m != null && m != last) {
              last = m;
              jumps++;
              moved = p.now + m.difference(p.video.clock.now());
            }
          }
          while (p.now < moved + ms(after)) {
            await p.advance(ms(5), step: ms(5));
          }
          final tap = p.now;
          await p.engine.setSpeed(1.0);
          await p.advance(sec(2.2), step: ms(5));
          final said = [
            for (final c in p.clicks)
              if (c.at > moved - ms(500) && c.at < tap + sec(2))
                (number[c.sound], (c.at - moved).inMilliseconds),
          ];
          var dup = false;
          for (var i = 1; i < said.length; i++) {
            if (said[i].$1 == said[i - 1].$1) dup = true;
          }
          expect(dup, isFalse, reason: said.toString());
          say(
            '判 ${dup ? "不过" : "过"} A $bpm 拍/分 提前量 $lead，$from×→1.0×，走起来后 $after：${said.map((e) => "${e.$1}@${e.$2}").join(" ")}',
          );
          await tester.pumpWidget(const SizedBox());
          await p.advance(sec(3));
        });
      }
    }
  }
}
