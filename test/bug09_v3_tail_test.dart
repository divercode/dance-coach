// BUG-09 第三版 UT-23 / AC-18 离 B 点不到 1 秒暂停再继续，第一个数不连念两声（2.7 第 9 条）。
// 产品经理写的检查（原样搬进来，原来只打印"判 过 / 不过"，现在不过就失败）。
// 产品经理的一次性检查（只在临时副本里）：离 B 点不到 1 秒时暂停、再继续，第一个数会不会连念两声。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';

final Map<int, int> number = {
  for (var n = 1; n <= 8; n++)
    for (final level in ClickLevel.values)
      ClickSound.indexFor(MetronomeSound.voice, n, level): n,
};
void say(String s) => debugPrint('PM| $s');

void main() {
  for (final speed in [1.0, 0.75, 0.5]) {
    for (final lead in [0, 60, 90, 200]) {
      for (final off in [0, -30, 30]) {
        // 存着的"接着播"样本比真的多多少
        testWidgets('T $speed $lead $off', (tester) async {
          final p = await open(
            tester,
            a: 13,
            b: 17,
            config: noCountdown.copyWith(speed: speed),
            duration: sec(120),
            metronome: ticking.copyWith(soundLeadMs: lead),
            grid: grid120,
          );
          p.video
            ..seekDecodeFor = ((_) => ms(150))
            ..playLatency = ms(64)
            ..seekThenStart = true
            ..earlyReport = ms(70)
            ..earlyFor = ms(100)
            ..commandLatency = ms(20)
            ..pauseDrain = ms(70);
          final t = StartLatencyTracker.instance;
          void seed() {
            t.load(StartLatencyModel());
            for (var i = 0; i < 4; i++) {
              t.record(StartKind.resume, ms(84));
              t.record(StartKind.seek, ms(234), a: sec(13));
              for (final k in StartKind.values) {
                if (k.name == 'cont') t.record(k, ms(14 + off));
              }
            }
          }

          seed();
          await pressPlay(p);
          await p.advance(sec(1), step: ms(16));
          final bad = <String>[];
          var tries = 0;
          // 停在离 B 点（真实时间）1.2 秒到一拍半之间的各处。
          for (var left = 1200; left > 760 / speed && left > 0; left -= 37) {
            for (final wait in [300, 2000]) {
              final want = sec(17) - ms((left * speed).round());
              var guard = 0;
              while (p.position > sec(14.5) && guard++ < 800) {
                await p.advance(ms(16), step: ms(16));
              }
              while (p.position < want && guard++ < 3000) {
                await p.advance(ms(4), step: ms(4));
              }
              await pressPlay(p);
              await p.advance(ms(wait), step: ms(16));
              seed();
              final n0 = p.clicks.length;
              final from = p.engine.position.value;
              await pressPlay(p);
              await p.advance(ms((560 / speed).round()), step: ms(16));
              tries++;
              final c = [
                for (final x in p.clicks.skip(n0))
                  (number[x.sound], x.at.inMilliseconds),
              ];
              for (var i = 1; i < c.length; i++) {
                if (c[i].$1 == c[i - 1].$1 && c[i].$2 - c[i - 1].$2 < 400) {
                  bad.add(
                    '停在 ${from.inMilliseconds}、隔 $wait："${c[i].$1}"连念，隔 ${c[i].$2 - c[i - 1].$2}ms',
                  );
                }
              }
            }
          }
          say(
            '判 ${bad.isEmpty ? "过" : "不过"} $speed× 提前 $lead 样本差 $off：$tries 次里 ${bad.length} 次连念${bad.isEmpty ? "" : "｜${bad.take(3).join("｜")}"}',
          );
          expect(bad, isEmpty);
          await tester.pumpWidget(const SizedBox());
          await p.advance(sec(3));
        });
      }
    }
  }
}
