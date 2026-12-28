// OPT-10 第一批：先录上再数拍、倒计时正好接上第一拍（需求 2.1）。
//
// 假摄像头、假播放器、假时钟。"原视频走起来"用假播放器内部记的真正开始走的时刻
// （[FakePlayer.startedAt]），滴答声用 [SilentTick] 记下的时刻，加上声音提前量就是听到的时刻。
import 'dart:io';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/skin/skin_widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_media.dart';

Duration ms(num v) => Duration(microseconds: (v * 1000).round());
Duration sec(num v) => Duration(microseconds: (v * 1e6).round());

const beats4 = PracticeConfig(
  countdownType: CountdownType.beats,
  countdownBeats: 4,
);
const seconds3 = PracticeConfig(countdownSeconds: 3);

typedef Fakes = ({FakeCamera camera, FakeVideo video, FakeNative native});

/// 录制页用的起播延迟先存一个样本（"先用同样的起播延迟录 1 条，从第 2 条起量"）。
void seedRecordLatency(int playMs) => resetRecordStartLatency(
  StartLatencyModel()
    ..record(AudioOutput.speaker, StartKind.resume, playMs)
    ..record(AudioOutput.speaker, StartKind.resume, playMs),
);

Widget page({
  Duration a = const Duration(seconds: 10),
  Duration b = const Duration(seconds: 12),
  double speed = 1,
  PracticeConfig config = beats4,
  BeatGrid? grid = const BeatGrid(bpm: 120),
  int lead = 0,
}) => MaterialApp(
  home: RecordPage(
    videoPath: 'source.mp4',
    a: a,
    b: b,
    speed: speed,
    mirrored: false,
    config: config,
    bpm: grid?.bpm,
    grid: grid,
    soundLeadMs: lead,
  ),
);

Future<void> tapStart(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 500; i++) {
    if (find.text('开始').evaluate().isNotEmpty) break;
    await tester.pump(ms(20));
  }
  await tester.tap(find.text('开始'));
}

Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  Duration limit = const Duration(seconds: 30),
  Duration step = const Duration(milliseconds: 10),
}) async {
  var t = Duration.zero;
  while (!done()) {
    if (t > limit) fail('等了 $limit 还没到');
    await tester.pump(step);
    t += step;
  }
}

Future<void> finishUp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(sec(3));
}

/// 起播点之后（含起播点）的第一拍。
Duration firstBeatFrom(BeatGrid g, Duration p) =>
    g.beatTime((g.beatIndexAt(p) - 1e-4).ceil());

/// 原视频真正走到 [t]（视频里的位置）的时刻。
DateTime whenAt(DateTime started, Duration startPoint, Duration t, double sp) =>
    started.add(
      Duration(microseconds: ((t - startPoint).inMicroseconds / sp).round()),
    );

/// 点"开始"，一直走到原视频真正走起来以后 [after]。返回录制页的原视频。
Future<FakePlayer> startAndRun(
  WidgetTester tester,
  Fakes f, {
  Duration after = const Duration(milliseconds: 800),
}) async {
  await tapStart(tester);
  final src = f.video.source!;
  final clock = tester.binding.clock;
  await pumpUntil(
    tester,
    () =>
        src.startedAt != null && clock.now().isAfter(src.startedAt!.add(after)),
  );
  return src;
}

void main() {
  group('UT-01 / AC-1 最后一声到起播点之后的第一拍正好一拍', () {
    // 每个取值至少出现两次（测试文档第 1 节）。
    for (final (camMs, playMs, speed, lead) in [
      (300, 50, 1.0, 0),
      (600, 150, 0.5, 200),
      (1000, 300, 1.5, 0),
      (1800, 50, 0.5, 0),
      (300, 300, 1.0, 200),
      (1800, 150, 1.5, 200),
      (600, 50, 1.5, 0),
      (1000, 150, 1.0, 200),
    ]) {
      testWidgets(
        '按拍：摄像头 ${camMs}ms 才录上、起播 ${playMs}ms、$speed×、提前量 ${lead}ms',
        (tester) async {
          final f = installFakes(tester);
          f.camera.firstFrameDelay = ms(camMs);
          f.video.playLatency = ms(playMs);
          seedRecordLatency(playMs);
          const grid = BeatGrid(bpm: 120);
          await tester.pumpWidget(page(speed: speed, lead: lead));
          final src = await startAndRun(tester, f);
          final last = fakeTicks.last;
          expect(fakeTicks, hasLength(4), reason: '按拍数 4 拍');
          for (var i = 1; i < fakeTicks.length; i++) {
            final d = fakeTicks[i].at.difference(fakeTicks[i - 1].at);
            expect(
              (d.inMilliseconds - (500 / speed).round()).abs(),
              lessThanOrEqualTo(30),
            );
          }
          expect(last.last, isTrue);
          final heard = last.at.add(ms(lead));
          final one = whenAt(
            src.startedAt!,
            sec(10),
            firstBeatFrom(grid, sec(10)),
            speed,
          );
          final gap = one.difference(heard).inMilliseconds;
          final beat = (500 / speed).round();
          // ignore: avoid_print
          print('按拍 $camMs/$playMs/$speed×/$lead：最后一声到第一拍 ${gap}ms（该 $beat）');
          expect((gap - beat).abs(), lessThanOrEqualTo(30));
          await finishUp(tester);
        },
      );
    }

    for (final (camMs, playMs, speed, lead) in [
      (300, 50, 1.0, 0),
      (1800, 300, 0.5, 200),
      (1000, 150, 1.5, 200),
      (600, 300, 1.0, 0),
    ]) {
      testWidgets(
        '按秒：摄像头 ${camMs}ms、起播 ${playMs}ms、$speed×、提前量 ${lead}ms：最后一声到走起来正好 1 秒',
        (tester) async {
          final f = installFakes(tester);
          f.camera.firstFrameDelay = ms(camMs);
          f.video.playLatency = ms(playMs);
          seedRecordLatency(playMs);
          await tester.pumpWidget(
            page(speed: speed, lead: lead, config: seconds3, grid: null),
          );
          final src = await startAndRun(tester, f);
          expect(fakeTicks, hasLength(3), reason: '按秒数 3 秒');
          // 每一声都按提前量提前发：第一下也来得及（先整体等提前量那么久），间隔都是 1 秒。
          for (var i = 1; i < fakeTicks.length; i++) {
            final d = fakeTicks[i].at.difference(fakeTicks[i - 1].at);
            expect((d.inMilliseconds - 1000).abs(), lessThanOrEqualTo(30));
          }
          final heard = fakeTicks.last.at.add(ms(lead));
          final gap = src.startedAt!.difference(heard).inMilliseconds;
          // ignore: avoid_print
          print('按秒 $camMs/$playMs/$speed×/$lead：最后一声到走起来 ${gap}ms');
          expect((gap - 1000).abs(), lessThanOrEqualTo(30));
          await finishUp(tester);
        },
      );
    }
  });

  group('UT-01b 起播点不在拍子上', () {
    testWidgets('120 BPM、A 在拍子后面 0.2 秒：最后一声到 A 之后的第一拍正好一拍', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      const grid = BeatGrid(bpm: 120);
      final a = sec(10.2);
      await tester.pumpWidget(page(a: a, b: sec(12.2)));
      final src = await startAndRun(tester, f);
      final heard = fakeTicks.last.at;
      final one = whenAt(src.startedAt!, a, firstBeatFrom(grid, a), 1);
      final gap = one.difference(heard).inMilliseconds;
      // ignore: avoid_print
      print('A 不在拍子上：最后一声到第一拍 ${gap}ms');
      expect((gap - 500).abs(), lessThanOrEqualTo(30));
      await finishUp(tester);
    });

    testWidgets('100 BPM、提前进入 1.5 秒：最后一声到起播点之后的第一拍正好一拍', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      const grid = BeatGrid(bpm: 100);
      final a = grid.beatTime(24); // 14.4 秒，"一"
      final start = a - sec(1.5);
      await tester.pumpWidget(
        page(
          a: a,
          b: a + sec(2.4),
          grid: grid,
          config: beats4.copyWith(leadInSeconds: 1.5),
        ),
      );
      final src = await startAndRun(tester, f);
      final heard = fakeTicks.last.at;
      final one = whenAt(src.startedAt!, start, firstBeatFrom(grid, start), 1);
      final gap = one.difference(heard).inMilliseconds;
      // ignore: avoid_print
      print('提前进入 1.5 秒：最后一声到第一拍 ${gap}ms');
      expect((gap - 600).abs(), lessThanOrEqualTo(30));
      // 原视频从起播点开始放（A 前 1.5 秒）。
      expect(
        (src.position - start).inMilliseconds,
        greaterThan(0),
        reason: '从起播点走起来',
      );
      await finishUp(tester);
    });
  });

  testWidgets('UT-01c 练习页记的起播是 10ms、录制页实际 100ms：第 1 条之后就准，练习页的估计不变', (
    tester,
  ) async {
    final f = installFakes(tester);
    f.video.playLatency = ms(100);
    for (var i = 0; i < 3; i++) {
      StartLatencyTracker.instance.record(StartKind.resume, ms(10));
    }
    resetRecordStartLatency();
    const grid = BeatGrid(bpm: 120);
    final gaps = <int>[];
    for (var take = 0; take < 3; take++) {
      await tester.pumpWidget(page());
      final ticks0 = fakeTicks.length;
      final src = await startAndRun(tester, f);
      final heard = fakeTicks[ticks0 + 3].at;
      final one = whenAt(
        src.startedAt!,
        sec(10),
        firstBeatFrom(grid, sec(10)),
        1,
      );
      gaps.add(one.difference(heard).inMilliseconds);
      await pumpUntil(tester, () => f.native.exports.length > take);
      await finishUp(tester);
    }
    // ignore: avoid_print
    print(
      '三条的最后一声到第一拍：$gaps；练习页估计 '
      '${StartLatencyTracker.instance.estimate(StartKind.resume).inMilliseconds}ms，'
      '录制页估计 ${recordStartEstimate().inMilliseconds}ms',
    );
    expect((gaps[1] - 500).abs(), lessThanOrEqualTo(30));
    expect((gaps[2] - 500).abs(), lessThanOrEqualTo(30));
    expect(StartLatencyTracker.instance.estimate(StartKind.resume), ms(10));
    expect(
      (recordStartEstimate().inMilliseconds - 100).abs(),
      lessThanOrEqualTo(5),
    );
  });

  group('UT-02 怎么数', () {
    /// 录到数完，记下大数字依次显示过的数和滴答声的个数。
    Future<(List<String>, int)> count(
      WidgetTester tester, {
      required PracticeConfig config,
      BeatGrid? grid = const BeatGrid(bpm: 120),
      Duration a = const Duration(seconds: 10),
    }) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      await tester.pumpWidget(
        page(config: config, grid: grid, a: a, b: a + sec(2)),
      );
      await tapStart(tester);
      final shown = <String>[];
      final src = f.video.source!;
      for (var i = 0; i < 1500 && src.startedAt == null; i++) {
        await tester.pump(ms(10));
        final o = find.byType(CountdownOverlay).evaluate();
        if (o.isEmpty) continue;
        final n = (o.first.widget as CountdownOverlay).number;
        if (n.isNotEmpty && (shown.isEmpty || shown.last != n)) shown.add(n);
      }
      await tester.pump(sec(1));
      final ticks = fakeTicks.length;
      await finishUp(tester);
      return (shown, ticks);
    }

    testWidgets('① 有网格、按拍、A 在"一"："五六七八"接"一"', (tester) async {
      final (shown, ticks) = await count(tester, config: beats4, a: sec(12));
      expect(shown, ['5', '6', '7', '8']);
      expect(ticks, 4);
    });

    testWidgets('② A 在"三"：数"七八一二"，接"三"', (tester) async {
      final (shown, _) = await count(tester, config: beats4, a: sec(13));
      expect(shown, ['7', '8', '1', '2']);
    });

    testWidgets('④ 有网格、按秒 5 秒：5 声滴答，数 5 到 1', (tester) async {
      final (shown, ticks) = await count(
        tester,
        config: const PracticeConfig(countdownSeconds: 5),
      );
      expect(shown, ['5', '4', '3', '2', '1']);
      expect(ticks, 5);
    });

    testWidgets('⑤ 没有网格、练习页选按拍：按秒（3 秒）', (tester) async {
      final (shown, ticks) = await count(tester, config: beats4, grid: null);
      expect(shown, ['3', '2', '1']);
      expect(ticks, 3);
    });

    testWidgets('⑥ 练习页关了倒计时：有网格数 4 拍，没有的数 3 秒', (tester) async {
      const off = PracticeConfig(countdownType: CountdownType.off);
      final (withGrid, t1) = await count(tester, config: off, a: sec(12));
      expect(withGrid, ['5', '6', '7', '8']);
      expect(t1, 4);
      final (noGrid, t2) = await count(tester, config: off, grid: null);
      expect(noGrid, ['3', '2', '1']);
      expect(t2, 3);
    });

    testWidgets('⑦ 练习页关了"滴答声"：照样响', (tester) async {
      final (_, ticks) = await count(
        tester,
        config: beats4.copyWith(countdownSound: false),
      );
      expect(ticks, 4);
    });

    testWidgets('⑧ "只在第 1 遍倒计时"：每次都数', (tester) async {
      final (shown, _) = await count(
        tester,
        config: beats4.copyWith(
          countdownTrigger: CountdownTrigger.firstLoopOnly,
        ),
        a: sec(12),
      );
      expect(shown, ['5', '6', '7', '8']);
    });

    testWidgets('"最少数 3 下"的规则不要了：练习页设 2 拍就数 2 拍', (tester) async {
      final (shown, ticks) = await count(
        tester,
        config: beats4.copyWith(countdownBeats: 2),
        a: sec(12),
      );
      expect(shown, ['7', '8']);
      expect(ticks, 2);
    });
  });

  group('UT-05 / AC-4 正在打开录像、数拍、命令已经提前发出去时点"取消"', () {
    // 起播 300ms，播放命令在最后一下之后约 0.2 秒发；分别在摄像头还在启动、数到一半、
    // 命令刚发出去时取消。
    for (final (name, wait) in [
      ('正在打开录像', 200),
      ('数拍中', 1800),
      ('播放命令已经发出去', 2950),
    ]) {
      testWidgets('$name时取消：停录、删文件、原视频停在起播点；再点"开始"能录完', (tester) async {
        final f = installFakes(tester);
        f.camera.firstFrameDelay = ms(500);
        f.video.playLatency = ms(300);
        seedRecordLatency(300);
        await tester.pumpWidget(page());
        await tapStart(tester);
        final src = f.video.source!;
        await tester.pump(ms(wait));
        expect(find.text('取消'), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pump(sec(1));
        expect(find.text('开始'), findsOneWidget);
        expect(f.camera.recording, isFalse);
        for (final path in f.camera.files) {
          expect(File(path).existsSync(), isFalse, reason: '临时录像删掉了');
        }
        expect(src.playing, isFalse);
        expect(
          (src.position - sec(10)).inMilliseconds.abs(),
          lessThanOrEqualTo(1),
        );
        await tester.tap(find.text('开始'));
        await pumpUntil(tester, () => f.native.exports.isNotEmpty);
        expect(f.native.exports.first['sourceStartMs'], 10000);
        await finishUp(tester);
      });
    }
  });

  group('UT-07 / AC-6 提前录像以后成品对得上，从 A 点开始', () {
    for (final (leadIn, speed, a) in [
      (0.0, 1.0, 10.0),
      (2.0, 1.0, 10.0),
      (2.0, 0.5, 10.0),
      (0.0, 1.5, 10.0),
      (2.0, 1.5, 10.0),
      // A 前面不够长：从 0:00 开始。
      (2.0, 1.0, 1.0),
    ]) {
      testWidgets('提前进入 ${leadIn}s、$speed×、A=${a}s', (tester) async {
        final f = installFakes(tester);
        f.camera.firstFrameDelay = ms(700);
        seedRecordLatency(120);
        final aa = sec(a);
        final bb = aa + sec(2 * speed);
        await tester.pumpWidget(
          page(
            a: aa,
            b: bb,
            speed: speed,
            config: beats4.copyWith(leadInSeconds: leadIn),
          ),
        );
        await tapStart(tester);
        final src = f.video.source!;
        await pumpUntil(tester, () => f.native.exports.isNotEmpty);
        final e = f.native.exports.first;
        final start = aa - sec(leadIn) < Duration.zero
            ? Duration.zero
            : aa - sec(leadIn);
        // 录像第 recordingStartMs 毫秒那一刻，原视频真正在 A 点。
        final passA = whenAt(src.startedAt!, start, aa, speed);
        final truth = passA.difference(f.camera.frame0!).inMilliseconds;
        // ignore: avoid_print
        print(
          '提前进入 $leadIn/$speed×/A=$a：录像从 ${e['recordingStartMs']}，真实 $truth；'
          '原视频 ${e['sourceStartMs']}～${e['sourceEndMs']}',
        );
        expect(e['sourceStartMs'], aa.inMilliseconds);
        expect(
          ((e['recordingStartMs']! as int) - truth).abs(),
          lessThanOrEqualTo(33),
        );
        expect(
          ((e['sourceEndMs']! as int) - bb.inMilliseconds).abs(),
          lessThanOrEqualTo(33),
        );
        await finishUp(tester);
      });
    }
  });

  group('UT-11b A 点以后不到 1 秒就停了、点了"提前结束"：作废', () {
    testWidgets('提前进入 2 秒、开播后 1.5 秒被打断：作废，删文件，能马上重新开始', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      // 起播点 8 秒，开播后 1.5 秒 = 9.5 秒（还没到 A 点）。
      f.video.stallAt = sec(9.5);
      f.video.stallFor = sec(3);
      await tester.pumpWidget(page(config: beats4.copyWith(leadInSeconds: 2)));
      await tapStart(tester);
      await tester.pump(ms(100)); // 按钮先变成"取消"
      await pumpUntil(
        tester,
        () =>
            find.text('开始').evaluate().isNotEmpty ||
            f.native.exports.isNotEmpty,
      );
      expect(find.textContaining('作废'), findsOneWidget);
      expect(f.native.exports, isEmpty);
      for (final path in f.camera.files) {
        expect(File(path).existsSync(), isFalse);
      }
      await finishUp(tester);
    });

    testWidgets('提前进入 2 秒、开播后 1.5 秒点"提前结束"：作废', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      await tester.pumpWidget(
        page(b: sec(14), config: beats4.copyWith(leadInSeconds: 2)),
      );
      await tapStart(tester);
      final src = f.video.source!;
      final clock = tester.binding.clock;
      await pumpUntil(
        tester,
        () =>
            src.startedAt != null &&
            clock.now().isAfter(src.startedAt!.add(sec(1.5))),
      );
      await tester.tap(find.text('提前结束'));
      await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      expect(find.textContaining('作废'), findsOneWidget);
      expect(f.native.exports, isEmpty);
      await finishUp(tester);
    });

    testWidgets('提前进入 2 秒、开播后 4 秒被打断：保留 A 点以后的 2.0 秒，成品从 A 点开始', (
      tester,
    ) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      f.video.stallAt = sec(12);
      f.video.stallFor = sec(3);
      await tester.pumpWidget(
        page(b: sec(16), config: beats4.copyWith(leadInSeconds: 2)),
      );
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await tester.pump(ms(300));
      expect(find.textContaining('2.0 秒'), findsWidgets);
      expect(f.native.exports.first['sourceStartMs'], 10000);
      await finishUp(tester);
    });
  });

  group('UT-13 / AC-9 练习页的重复、休息、渐进加速、分解练习都不管', () {
    for (final (name, config) in [
      (
        '渐进加速（正练到 0.8×）',
        beats4.copyWith(trainerEnabled: true, trainerStart: 0.6),
      ),
      ('逐个八拍', beats4.copyWith(drillMode: DrillMode.each)),
      ('累加', beats4.copyWith(drillMode: DrillMode.build)),
      ('无限重复', beats4.copyWith(repeatCount: 0)),
      ('练完继续播', beats4.copyWith(endAction: EndAction.continuePlaying)),
      ('每遍休息', beats4.copyWith(restSeconds: 3)),
    ]) {
      testWidgets('$name：按进来时的速度从起播点放到 B 点，只放一遍', (tester) async {
        final f = installFakes(tester);
        seedRecordLatency(120);
        await tester.pumpWidget(page(b: sec(18), speed: 0.8, config: config));
        await tapStart(tester);
        final src = f.video.source!;
        await pumpUntil(tester, () => f.native.exports.isNotEmpty);
        final e = f.native.exports.first;
        expect(e['sourceStartMs'], 10000);
        expect(
          ((e['sourceEndMs']! as int) - 18000).abs(),
          lessThanOrEqualTo(33),
        );
        expect(src.rate, 0.8);
        expect(f.native.exports, hasLength(1));
        await finishUp(tester);
      });
    }
  });
}
