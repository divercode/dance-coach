// BUG-09 第三版 UT-19 / AC-15 换遍接着倒计时、休息时命令慢（2.7 第 6 条）。
// 产品经理验收第二版时写的检查（原样搬进来，原来只打印"判 过 / 不过"，现在不过就失败）。
// 产品经理的一次性检查（只在临时副本里）：审查员报的几条——分解练习、提前进入、短尾巴、B 点不在拍子上、慢慢改对。
// 每一拍真正播到的时刻用假播放器真正走到哪来算；念早念晚已扣掉提前量和咬字。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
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
const onset = {1: 25, 2: 0, 3: 50, 4: 50, 5: 20, 6: 45, 7: 90, 8: 40};
void say(String s) => debugPrint('PM| $s');
void judge(String name, List<String> wrong) {
  say(
    '判 ${wrong.isEmpty ? "过" : "不过"} $name${wrong.isEmpty ? "" : "：${wrong.take(6).join("；")}${wrong.length > 6 ? "；…共 ${wrong.length} 处" : ""}"}',
  );
  expect(wrong, isEmpty, reason: name);
}

class Sample {
  Sample(this.t, this.pos, this.phase, this.speed, this.loop);
  final Duration t, pos;
  final PracticePhase phase;
  final double speed;
  final int loop;
}

class Cross {
  Cross(this.t, this.k, this.speed, this.start);
  final Duration t;
  final int k;
  final double speed;
  final bool start;
}

/// 从点播放起录下真正的位置，找出每一拍真正播到的时刻。
class Tr {
  Tr(this.p, this.grid);
  final PlayerHarness p;
  final BeatGrid grid;
  final s = <Sample>[];
  final cross = <Cross>[];
  int n0 = 0;
  DateTime? _last;
  final starts = <(Duration, Duration)>[];
  void begin() {
    n0 = p.clicks.length;
    _last = p.player.movedAt;
  }

  Future<void> run(Duration d, {int f = 5}) async {
    for (var left = d; left > Duration.zero; left -= ms(f)) {
      await p.advance(ms(f), step: ms(f));
      final m = p.player.movedAt;
      if (m != null && m != _last) {
        _last = m;
        starts.add((
          p.now + m.difference(p.video.clock.now()),
          p.player.movedFrom,
        ));
      }
      s.add(
        Sample(
          p.now,
          p.position,
          p.engine.phase,
          p.player.speed,
          p.engine.loopIndex,
        ),
      );
    }
  }

  void solve() {
    final ups = <(Duration, Duration)>[]; // 去掉还没走起来就又换了的
    for (var i = 0; i < starts.length; i++) {
      if (i + 1 < starts.length && starts[i + 1].$1 - starts[i].$1 < ms(5)) {
        continue;
      }
      ups.add(starts[i]);
    }
    for (final (t, from) in ups) {
      final k = grid.beatIndexAt(from);
      final sp = s.firstWhere((e) => e.t >= t, orElse: () => s.last).speed;
      if ((k - k.round()).abs() * grid.beatMicros < 3000) {
        cross.add(Cross(t, k.round(), sp, true));
      }
    }
    for (var i = 1; i < s.length; i++) {
      final a = s[i - 1], b = s[i];
      final d = b.pos - a.pos;
      if (d <= Duration.zero || d > (b.t - a.t) * (b.speed * 1.6)) continue;
      for (
        var k = grid.beatIndexAt(a.pos).ceil();
        k <= grid.beatIndexAt(b.pos).floor();
        k++
      ) {
        final at = b.t - (b.pos - grid.beatTime(k)) * (1 / b.speed);
        if (cross.any((c) => c.k == k && (c.t - at).abs() < ms(40))) continue;
        cross.add(Cross(at, k, b.speed, false));
      }
    }
    cross.sort((x, y) => x.t.compareTo(y.t));
  }

  /// 逐拍核对：漏念、念两遍、差多少；没有对应的拍子却念了的（倒计时里的不算）。
  List<String> check({
    required int lead,
    int tol = 40,
    bool voice = true,
    bool offs = true,
  }) {
    final wrong = <String>[];
    final used = <int>{};
    final cl = p.clicks;
    for (final c in cross.where((c) => c.t < s.last.t - ms(300))) {
      final n = (c.k % 8 + 8) % 8 + 1;
      final beat = grid.beatMicros / 1000 / c.speed;
      final at = c.t - ms(lead + (voice ? onset[n]! : 0));
      final hit = [
        for (var i = n0; i < cl.length; i++)
          if ((!voice || number[cl[i].sound] == n) &&
              (cl[i].at - at).inMilliseconds.abs() <
                  beat * (voice ? 0.9 : 0.45))
            i,
      ];
      final after = s
          .firstWhere((e) => e.t >= c.t + ms(180), orElse: () => s.last)
          .phase;
      final endB =
          !c.start &&
          (after == PracticePhase.countdown || after == PracticePhase.resting);
      if (endB) {
        final near = [
          for (final i in hit)
            if ((cl[i].at - at).inMilliseconds.abs() < beat * 0.45) i,
        ];
        used.addAll(near);
        if (near.isNotEmpty) wrong.add('${c.t.inMilliseconds}ms B 点多念一声“$n”');
        continue;
      }
      if (after == PracticePhase.finished || after == PracticePhase.idle) {
        used.addAll(hit);
        continue;
      }
      used.addAll(hit);
      final d = [for (final i in hit) (cl[i].at - at).inMilliseconds];
      final name =
          '${c.t.inMilliseconds}ms ${voice ? "“$n”" : "拍$n"}${c.start ? "(开头)" : ""}';
      if (hit.isEmpty) {
        wrong.add('$name 漏');
      } else if (hit.length > 1) {
        wrong.add('$name 念了 ${hit.length} 遍 ${d.join("、")}');
      } else if (offs && d.first.abs() > tol) {
        wrong.add('$name 差 ${d.first}');
      }
    }
    for (var i = n0; i < cl.length; i++) {
      if (used.contains(i) || cl[i].at > s.last.t - ms(400)) continue;
      final ph = s
          .firstWhere((e) => e.t >= cl[i].at, orElse: () => s.last)
          .phase;
      if (ph == PracticePhase.countdown || ph == PracticePhase.resting) {
        continue;
      }
      wrong.add(
        '${cl[i].at.inMilliseconds}ms 多了一声${voice ? "“${number[cl[i].sound]}”" : ""}',
      );
    }
    return wrong;
  }

  String words() =>
      [for (final c in p.clicks.skip(n0)) '${number[c.sound] ?? "嗒"}'].join();
}

Future<PlayerHarness> openIt(
  WidgetTester tester, {
  required num a,
  required num b,
  required PracticeConfig config,
  required BeatGrid grid,
  required int lead,
  bool voice = true,
  int early = 70,
  int span = 100,
  bool slow = false,
  int decode = 200,
  int play = 64,
  int command = 0,
  bool seedJump = true,
  bool seedStart = true,
}) async {
  final p = await open(
    tester,
    a: a,
    b: b,
    config: config,
    duration: sec(120),
    grid: grid,
    latency: ms(command),
    metronome: MetronomeSettings(
      enabled: true,
      promptedOutputs: const {'speaker'},
      soundLeadMs: lead,
      sound: voice ? MetronomeSound.voice : MetronomeSound.click,
    ),
  );
  final t = StartLatencyTracker.instance;
  if (seedStart) {
    for (var i = 0; i < 8; i++) {
      t.record(StartKind.resume, ms(play));
    }
  }
  if (seedJump) {
    for (var s = 0.0; s < 60; s += 0.25) {
      for (var i = 0; i < 3; i++) {
        t.record(StartKind.seek, ms(decode + play), a: sec(s));
      }
    }
  }
  p.video
    ..seekDecodeFor = ((_) => ms(decode))
    ..playLatency = ms(play)
    ..seekThenStart = true
    ..earlyReport = ms(early)
    ..earlyFor = ms(span)
    ..earlyGradual = slow;
  return p;
}

Future<void> done(WidgetTester tester, PlayerHarness p) async {
  await tester.pumpWidget(const SizedBox());
  await p.advance(sec(3));
}

void main() {
  // D8 每遍休息 1 秒（倒计时关 / 仅第一遍），命令 0 / 20 / 45ms：B 点多不多念、开头漏不漏。
  for (final cd in [CountdownType.off, CountdownType.beats]) {
    for (final mode in [DrillMode.each, DrillMode.off]) {
      for (final command in [0, 20, 45]) {
        for (final lead in [0, 90]) {
          testWidgets('D8 $cd $mode $command $lead', (tester) async {
            const grid = BeatGrid(bpm: 120);
            final p = await openIt(
              tester,
              a: 8,
              b: mode == DrillMode.each ? 16 : 12,
              config: PracticeConfig(
                countdownType: cd,
                countdownBeats: 4,
                countdownTrigger: CountdownTrigger.firstLoopOnly,
                restSeconds: 1,
                drillMode: mode,
                repeatCount: mode == DrillMode.each ? 2 : 3,
              ),
              grid: grid,
              lead: lead,
              command: command,
            );
            final r = Tr(p, grid);
            r.begin();
            await pressPlay(p);
            await r.run(sec(mode == DrillMode.each ? 46 : 22));
            r.solve();
            judge(
              'D8 ${mode == DrillMode.each ? "逐个八拍" : "普通 3 遍"} 休息 1 秒 ${cd == CountdownType.off ? "不倒计时" : "倒计时仅第一遍"} 命令 ${command}ms 提前量 $lead',
              r.check(lead: lead, offs: false),
            );
            if (lead == 0) say('   念 ${r.words()}');
            await done(tester, p);
          });
        }
      }
    }
  }
}
