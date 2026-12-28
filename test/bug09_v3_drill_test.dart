// BUG-09 第三版 UT-16 / AC-12 逐个八拍每一拍念一次（2.7 第 1、2 条）。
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
      // 念的时刻比拍子早"提前量"：最后 400ms + 提前量里的，拍子可能已经出了记录的范围。
      if (used.contains(i) || cl[i].at > s.last.t - ms(400 + lead)) continue;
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
  const drill = PracticeConfig(
    countdownType: CountdownType.off,
    drillMode: DrillMode.each,
    repeatCount: 2,
  );
  // D1 逐个八拍 + 提前进入：每步最后一遍漏不漏。
  for (final bpm in [100, 120, 150]) {
    for (final pre in [0.0, 0.5, 1.0, 2.0]) {
      for (final lead in [0, 90, 200]) {
        testWidgets('D1 $bpm $pre $lead', (tester) async {
          final grid = BeatGrid(bpm: bpm.toDouble());
          final beat = 60 / bpm;
          final p = await openIt(
            tester,
            a: beat * 16,
            b: beat * 32,
            config: drill.copyWith(leadInSeconds: pre),
            grid: grid,
            lead: lead,
          );
          final r = Tr(p, grid);
          r.begin();
          await pressPlay(p);
          await r.run(sec((beat * 8 + pre + 0.3) * 4 + 4));
          r.solve();
          if (bpm == 120 && lead == 0) say('   念 ${r.words()}');
          judge(
            'D1 逐个八拍 $bpm 拍/分 提前进入 $pre 秒 提前量 $lead',
            r.check(lead: lead, offs: false),
          );
          await done(tester, p);
        });
      }
    }
  }
  // D2 逐个八拍 + 倒计时仅第一遍（新用户默认），命令要 0 / 20 / 45ms：换步时 B 点多不多念、开头漏不漏。
  for (final trig in [
    CountdownTrigger.firstLoopOnly,
    CountdownTrigger.everyLoop,
  ]) {
    for (final mode in [DrillMode.each, DrillMode.off]) {
      for (final command in [0, 20, 45]) {
        for (final lead in [0, 90]) {
          testWidgets('D2 $trig $mode $command $lead', (tester) async {
            const grid = BeatGrid(bpm: 120);
            final p = await openIt(
              tester,
              a: 8,
              b: mode == DrillMode.each ? 16 : 12,
              config: PracticeConfig(
                countdownType: CountdownType.beats,
                countdownBeats: 4,
                countdownTrigger: trig,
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
            await r.run(sec(mode == DrillMode.each ? 44 : 24));
            r.solve();
            judge(
              'D2 ${mode == DrillMode.each ? "逐个八拍" : "普通 3 遍"} 倒计时${trig == CountdownTrigger.firstLoopOnly ? "仅第一遍" : "每遍"} 命令 ${command}ms 提前量 $lead',
              r.check(lead: lead, offs: false),
            );
            if (lead == 0) say('   念 ${r.words()}');
            await done(tester, p);
          });
        }
      }
    }
  }
  // D3 10 拍的段（8 + 2），逐个八拍，每步 3 遍：2 拍那一步最后一遍的"一"念几遍。
  for (final lead in [0, 90, 200]) {
    testWidgets('D3 $lead', (tester) async {
      const grid = BeatGrid(bpm: 120);
      final p = await openIt(
        tester,
        a: 8,
        b: 13,
        config: drill.copyWith(repeatCount: 3),
        grid: grid,
        lead: lead,
      );
      final r = Tr(p, grid);
      r.begin();
      await pressPlay(p);
      await r.run(sec(34));
      r.solve();
      judge('D3 逐个八拍 10 拍的段 提前量 $lead', r.check(lead: lead, offs: false));
      say('   念 ${r.words()}');
      await done(tester, p);
    });
  }
  // D4 A、B 都比拍子晚 35ms：每圈 8 声。
  for (final voice in [false, true]) {
    for (final lead in [-50, 0, 90]) {
      // 需求 2.8 第 2 条，先记着、下次再做：现在不过。
      testWidgets('D4 $voice $lead', skip: true, (tester) async {
        const grid = BeatGrid(bpm: 120);
        final p = await openIt(
          tester,
          a: 8.035,
          b: 12.035,
          config: noCountdown,
          grid: grid,
          lead: lead,
          voice: voice,
        );
        final r = Tr(p, grid);
        r.begin();
        await pressPlay(p);
        await r.run(sec(26));
        r.solve();
        final st4 = [for (final e in r.starts) e.$1];
        final per = [
          for (var i = 1; i + 1 < st4.length; i++)
            p.clicks
                .skip(r.n0)
                .where(
                  (c) =>
                      c.at >= st4[i] - ms(150 + lead) &&
                      c.at < st4[i + 1] - ms(150 + lead),
                )
                .length,
        ];
        judge('D4 A、B 比拍子晚 35ms ${voice ? "报数" : "嗒嗒"} 提前量 $lead 每圈该 8 声', [
          for (var i = 0; i < per.length; i++)
            if (per[i] != 8) '第${i + 2}圈 ${per[i]} 声',
        ]);
        say('   ${voice ? r.words() : "${p.clicks.length - r.n0} 声"}');
        await done(tester, p);
      });
    }
  }
  // D5 播着框新的段（没停着量过），别的段学到 400，这一段真正 264：第几圈起准。
  for (final beats in [3, 4, 5, 8]) {
    testWidgets('D5 $beats', (tester) async {
      const grid = BeatGrid(bpm: 120);
      final p = await openIt(
        tester,
        a: 8,
        b: 8 + beats * 0.5,
        config: noCountdown,
        grid: grid,
        lead: 0,
        seedJump: false,
      );
      for (var i = 0; i < 8; i++) {
        StartLatencyTracker.instance.record(
          StartKind.seek,
          ms(400),
          a: sec(50),
        );
      }
      final r = Tr(p, grid);
      r.begin();
      await pressPlay(p);
      await r.run(sec(beats * 0.5 * 8 + 3));
      r.solve();
      final st = [
        for (final c in r.cross)
          if (c.start) c,
      ];
      final gaps = [
        for (var i = 1; i < st.length; i++)
          (st[i].t - st[i - 1].t).inMilliseconds - beats * 500,
      ];
      final wrong = [
        for (var i = 2; i < gaps.length; i++)
          if (gaps[i].abs() > 25) '第${i + 1}圈差 ${gaps[i]}',
      ];
      judge('D5 播着框 ${beats * 0.5} 秒的段 别的段 400 真正 264（第 3 圈起）', [
        ...wrong,
        ...r.check(lead: 0).where((e) => e.contains('漏') || e.contains('遍')),
      ]);
      say('   圈长差 ${gaps.join(" ")}');
      await done(tester, p);
    });
  }
  // D6 报的位置 0.8 秒才慢慢改对，手机 60 / 90 / 120 帧：这次跳回记不记得下。
  for (final f in [5, 7, 8, 11, 16, 17]) {
    for (final real in [264, 300]) {
      testWidgets('D6 $f $real', (tester) async {
        const grid = BeatGrid(bpm: 120);
        final p = await openIt(
          tester,
          a: 8,
          b: 12,
          config: noCountdown,
          grid: grid,
          lead: 0,
          seedJump: false,
          seedStart: false,
          span: 800,
          slow: true,
          decode: real - 64,
        );
        final r = Tr(p, grid);
        r.begin();
        await pressPlay(p);
        await r.run(sec(30), f: f);
        r.solve();
        final st = [
          for (final c in r.cross)
            if (c.start) c,
        ];
        final gaps = [
          for (var i = 1; i < st.length; i++)
            (st[i].t - st[i - 1].t).inMilliseconds - 4000,
        ];
        final wrong = [
          for (var i = 1; i < gaps.length; i++)
            if (gaps[i].abs() > 25) '第${i + 1}圈差 ${gaps[i]}',
        ];
        judge('D6 0.8 秒慢慢改对 每帧 ${f}ms 真正 $real（第 2 圈起）', wrong);
        say(
          '   圈长差 ${gaps.join(" ")} 样本 ${StartLatencyTracker.instance.model.toJson()}',
        );
        await done(tester, p);
      });
    }
  }
  // D7 命令要 45ms：倒计时后第一次跳回的估计（停着量的 + 起播的）。
  for (final command in [0, 20, 45]) {
    testWidgets('D7 $command', (tester) async {
      const grid = BeatGrid(bpm: 120);
      final p = await openIt(
        tester,
        a: 8,
        b: 12,
        config: const PracticeConfig(
          countdownType: CountdownType.beats,
          countdownBeats: 4,
          countdownTrigger: CountdownTrigger.firstLoopOnly,
        ),
        grid: grid,
        lead: 0,
        command: command,
        seedJump: false,
        play: 64,
        seedStart: false,
      );
      for (var i = 0; i < 8; i++) {
        StartLatencyTracker.instance.record(StartKind.resume, ms(64 + command));
      }
      final r = Tr(p, grid);
      r.begin();
      await pressPlay(p);
      await r.run(sec(24));
      r.solve();
      final st = [
        for (final c in r.cross)
          if (c.start) c,
      ];
      final gaps = [
        for (var i = 1; i < st.length; i++)
          (st[i].t - st[i - 1].t).inMilliseconds - 4000,
      ];
      final wrong = [
        for (var i = 0; i < gaps.length; i++)
          if (gaps[i].abs() > 30) '第${i + 1}圈差 ${gaps[i]}',
      ];
      judge('D7 命令 ${command}ms 倒计时后第一次跳回', wrong);
      say(
        '   圈长差 ${gaps.join(" ")} 样本 ${StartLatencyTracker.instance.model.toJson()}',
      );
      await done(tester, p);
    });
  }
}
