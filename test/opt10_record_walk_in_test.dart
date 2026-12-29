// OPT-10 第三批：走位时间（需求 2.3、2.1 第 1 条、AC-3、AC-5）。
//
// 假摄像头、假播放器、假时钟。走位提示音用 [SilentTick.cue] 记下的时刻（[fakeCues]），
// 倒计时的滴答声是 [fakeTicks]，两种声音分开记。
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/skin/skin.dart';
import 'package:dance_coach/skin/skin_widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_media.dart';

Duration ms(num v) => Duration(microseconds: (v * 1000).round());
Duration sec(num v) => Duration(microseconds: (v * 1e6).round());

const beats4 = PracticeConfig(
  countdownType: CountdownType.beats,
  countdownBeats: 4,
);
const seconds3 = PracticeConfig(countdownSeconds: 3);

typedef Fakes = ({FakeCamera camera, FakeVideo video, FakeNative native});

void seedRecordLatency(int playMs) => resetRecordStartLatency(
  StartLatencyModel()
    ..record(AudioOutput.speaker, StartKind.resume, playMs)
    ..record(AudioOutput.speaker, StartKind.resume, playMs),
);

Widget page({
  double speed = 1,
  PracticeConfig config = beats4,
  BeatGrid? grid = const BeatGrid(bpm: 120),
  int lead = 0,
  int Function()? leadFn,
  Skin skin = Skin.classic,
}) => MaterialApp(
  home: SkinScope(
    controller: SkinController()..value = skin,
    child: RecordPage(
      videoPath: 'source.mp4',
      a: const Duration(seconds: 10),
      b: const Duration(seconds: 12),
      speed: speed,
      mirrored: false,
      config: config,
      bpm: grid?.bpm,
      grid: grid,
      soundLead: leadFn ?? () => lead,
    ),
  ),
);

Future<void> waitReady(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 500; i++) {
    if (find.text('开始').evaluate().isNotEmpty) return;
    await tester.pump(ms(20));
  }
  fail('没有准备好');
}

/// 点"开始"，返回点的时刻。
Future<DateTime> tapStart(WidgetTester tester) async {
  await waitReady(tester);
  await tester.tap(find.text('开始'));
  return tester.binding.clock.now();
}

Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  Duration limit = const Duration(seconds: 60),
  Duration step = const Duration(milliseconds: 10),
}) async {
  var t = Duration.zero;
  while (!done()) {
    if (t > limit) fail('等了 $limit 还没到');
    await tester.pump(step);
    t += step;
  }
}

/// 从 [from] 走到 [from] + [d]（每 10ms 一帧）。
Future<void> pumpTo(WidgetTester tester, DateTime from, Duration d) async {
  final clock = tester.binding.clock;
  await pumpUntil(tester, () => !clock.now().isBefore(from.add(d)));
  await tester.pump();
}

Future<void> finishUp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(sec(12));
}

int msBetween(DateTime a, DateTime b) => b.difference(a).inMilliseconds;

Duration firstBeatFrom(BeatGrid g, Duration p) =>
    g.beatTime((g.beatIndexAt(p) - 1e-4).ceil());

DateTime whenAt(DateTime started, Duration startPoint, Duration t, double sp) =>
    started.add(
      Duration(microseconds: ((t - startPoint).inMicroseconds / sp).round()),
    );

void main() {
  group('UT-04 / AC-3 走位 0 / 5 / 10 / 20 秒', () {
    for (final walk in [0, 5, 10, 20]) {
      testWidgets('走位 $walk 秒：剩 3 秒让摄像头开始录，最后 3 秒提示音，走完才数拍', (tester) async {
        final f = installFakes(tester, walkInSec: walk);
        await tester.pumpWidget(page());
        final t0 = await tapStart(tester);
        await tester.pump();
        if (walk > 0) {
          expect(find.text('走到镜头前'), findsOneWidget);
          expect(find.text('$walk'), findsOneWidget, reason: '大字显示剩余秒数');
          expect(find.text('马上开始').hitTestable(), findsOneWidget);
          expect(find.text('取消'), findsOneWidget);
          await pumpTo(tester, t0, ms(1500));
          expect(find.text('${walk - 1}'), findsOneWidget);
        } else {
          expect(find.text('正在打开录像…'), findsOneWidget);
          expect(find.text('马上开始').hitTestable(), findsNothing);
        }
        await pumpUntil(tester, () => fakeTicks.isNotEmpty);
        final cameraAt = msBetween(t0, f.camera.startCalledAt!);
        final want = walk > 3 ? (walk - 3) * 1000 : 0;
        expect(
          (cameraAt - want).abs(),
          lessThanOrEqualTo(20),
          reason: '摄像头 $cameraAt',
        );
        // 提示音：走位最后 3 秒每秒一声；走位 0 秒的没有。和倒计时的滴答声分开记。
        if (walk >= 3) {
          expect(fakeCues, hasLength(3));
          for (var k = 0; k < 3; k++) {
            final at = msBetween(t0, fakeCues[k]);
            expect((at - (walk - 3 + k) * 1000).abs(), lessThanOrEqualTo(20));
          }
          expect(fakeCues.last.isBefore(fakeTicks.first.at), isTrue);
        } else {
          expect(fakeCues, isEmpty);
        }
        // 走完才开始数：第一声不早于走位结束。
        expect(
          msBetween(t0, fakeTicks.first.at),
          greaterThanOrEqualTo(walk * 1000 - 20),
        );
        await pumpUntil(tester, () => f.native.exports.isNotEmpty);
        expect(f.native.exports.first['sourceStartMs'], 10000);
        await finishUp(tester);
      });
    }

    testWidgets('走位 10 秒：数拍时小字是"准备"', (tester) async {
      installFakes(tester, walkInSec: 10);
      await tester.pumpWidget(page());
      final t0 = await tapStart(tester);
      await pumpTo(tester, t0, ms(9900));
      expect(find.text('走到镜头前'), findsOneWidget);
      await pumpTo(tester, t0, ms(10100));
      expect(find.text('准备'), findsOneWidget);
      expect(find.text('走到镜头前'), findsNothing);
      await finishUp(tester);
    });

    testWidgets('没存过：默认 10 秒；选了 5 秒会记住，练习页的倒计时设置不变', (tester) async {
      installFakes(tester, walkInSec: null);
      await tester.pumpWidget(page());
      await waitReady(tester);
      final chip = tester.widget<ChoiceChip>(
        find.byKey(const ValueKey('record-walk-10')),
      );
      expect(chip.selected, isTrue);
      await tester.tap(find.byKey(const ValueKey('record-walk-5')));
      await tester.pump();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('recordWalkInSec'), 5);
      expect(prefs.getString('defaultConfig'), isNull, reason: '练习页设置没动');
      final t0 = await tapStart(tester);
      await pumpUntil(tester, () => fakeTicks.isNotEmpty);
      expect(msBetween(t0, fakeTicks.first.at), greaterThanOrEqualTo(4980));
      await finishUp(tester);

      // 再进来还是 5 秒。
      await tester.pumpWidget(page());
      await waitReady(tester);
      expect(
        tester
            .widget<ChoiceChip>(find.byKey(const ValueKey('record-walk-5')))
            .selected,
        isTrue,
      );
      await finishUp(tester);
    });
  });

  group('UT-01 走位 10 秒时最后一声到第一拍仍然正好一拍', () {
    for (final (camMs, playMs, speed, lead) in [
      (300, 50, 1.0, 0),
      (1800, 300, 0.5, 200),
      (1000, 150, 1.5, 200),
      (600, 300, 1.0, 0),
    ]) {
      testWidgets('按拍：摄像头 ${camMs}ms、起播 ${playMs}ms、$speed×、提前量 ${lead}ms', (
        tester,
      ) async {
        final f = installFakes(tester, walkInSec: 10);
        f.camera.firstFrameDelay = ms(camMs);
        f.video.playLatency = ms(playMs);
        seedRecordLatency(playMs);
        const grid = BeatGrid(bpm: 120);
        await tester.pumpWidget(page(speed: speed, lead: lead));
        await tapStart(tester);
        final src = f.video.source!;
        final clock = tester.binding.clock;
        await pumpUntil(
          tester,
          () =>
              src.startedAt != null &&
              clock.now().isAfter(src.startedAt!.add(ms(800))),
        );
        expect(fakeTicks, hasLength(4));
        final heard = fakeTicks.last.at.add(ms(lead));
        final one = whenAt(
          src.startedAt!,
          sec(10),
          firstBeatFrom(grid, sec(10)),
          speed,
        );
        final beat = (500 / speed).round();
        expect(
          (one.difference(heard).inMilliseconds - beat).abs(),
          lessThanOrEqualTo(30),
        );
        await finishUp(tester);
      });
    }

    testWidgets('按秒：走位 10 秒，最后一声到走起来正好 1 秒', (tester) async {
      final f = installFakes(tester, walkInSec: 10);
      f.camera.firstFrameDelay = ms(1000);
      f.video.playLatency = ms(150);
      seedRecordLatency(150);
      await tester.pumpWidget(page(config: seconds3, grid: null, lead: 200));
      await tapStart(tester);
      final src = f.video.source!;
      await pumpUntil(tester, () => src.startedAt != null);
      expect(fakeTicks, hasLength(3));
      final heard = fakeTicks.last.at.add(ms(200));
      expect(
        (src.startedAt!.difference(heard).inMilliseconds - 1000).abs(),
        lessThanOrEqualTo(30),
      );
      await finishUp(tester);
    });
  });

  group('UT-09 / AC-3 "马上开始"', () {
    testWidgets('摄像头还没开始录：跳过剩下的秒数，先"正在打开录像…"，录上再数', (tester) async {
      final f = installFakes(tester, walkInSec: 10);
      f.camera.firstFrameDelay = ms(1500);
      await tester.pumpWidget(page());
      final t0 = await tapStart(tester);
      await pumpTo(tester, t0, sec(1));
      expect(f.camera.starts, 0, reason: '走位剩 9 秒，还没让摄像头开始录');
      await tester.tap(find.text('马上开始'));
      final skipAt = tester.binding.clock.now();
      await tester.pump(ms(20));
      expect(find.text('正在打开录像…'), findsOneWidget);
      expect(f.camera.starts, 1);
      expect(fakeTicks, isEmpty);
      await pumpUntil(tester, () => fakeTicks.isNotEmpty);
      final frame0 = f.camera.frame0!;
      expect(fakeTicks.first.at.isBefore(frame0), isFalse, reason: '录上以后才数');
      expect(msBetween(skipAt, frame0), closeTo(1500, 20));
      expect(fakeCues, isEmpty, reason: '还没到最后 3 秒就跳过了，没有提示音');
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await finishUp(tester);
    });

    testWidgets('最后 3 秒里（已经录上了）：马上数拍，剩下的提示音不响', (tester) async {
      final f = installFakes(tester, walkInSec: 10);
      await tester.pumpWidget(page());
      final t0 = await tapStart(tester);
      await pumpTo(tester, t0, ms(8500));
      expect(f.camera.recording, isTrue);
      expect(fakeCues, hasLength(2));
      await tester.tap(find.text('马上开始'));
      await tester.pump(ms(20));
      expect(find.text('准备'), findsOneWidget);
      await pumpUntil(tester, () => fakeTicks.isNotEmpty);
      expect(fakeTicks.first.at.isBefore(t0.add(sec(10))), isTrue);
      await tester.pump(sec(2));
      expect(fakeCues, hasLength(2), reason: '跳过以后剩下的提示音不响');
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await finishUp(tester);
    });

    // 产品经理验收 2c9081a：点完"马上开始"它不见了，"取消"挪到正中间，点在右边那一截连点两下，
    // 第二下落在"取消"上。现在"马上开始"的位置留着，"取消"一直不动。
    for (final gap in [50, 150, 300]) {
      testWidgets('点在"马上开始"右边那一截连点两下（隔 ${gap}ms）：不会取消', (tester) async {
        final f = installFakes(tester, walkInSec: 10);
        f.camera.firstFrameDelay = ms(1500);
        await tester.pumpWidget(page());
        final t0 = await tapStart(tester);
        await pumpTo(tester, t0, sec(1));
        final skip = tester.getRect(find.text('马上开始'));
        final cancel = tester.getRect(find.text('取消'));
        final at = tester
            .getRect(find.byKey(const ValueKey('record-skip-walk')))
            .centerRight
            .translate(-6, 0);
        await tester.tapAt(at);
        await tester.pump(ms(gap));
        await tester.tapAt(at);
        await tester.pump(ms(20));
        expect(find.text('开始'), findsNothing, reason: '第二下没有落在"取消"上');
        expect(find.text('正在打开录像…'), findsOneWidget);
        expect(tester.getRect(find.text('取消')), cancel, reason: '"取消"没挪');
        expect(tester.getRect(find.text('马上开始')), skip, reason: '位置留着');
        await pumpUntil(tester, () => fakeTicks.isNotEmpty);
        expect(tester.getRect(find.text('取消')), cancel, reason: '数拍时也没挪');
        await pumpUntil(tester, () => f.native.exports.isNotEmpty);
        await finishUp(tester);
      });
    }

    testWidgets('走位 0 秒：打开录像、数拍时"取消"也在同一个位置', (tester) async {
      final f = installFakes(tester, walkInSec: 0);
      f.camera.firstFrameDelay = ms(800);
      await tester.pumpWidget(page());
      await tapStart(tester);
      await tester.pump(ms(20));
      expect(find.text('正在打开录像…'), findsOneWidget);
      final cancel = tester.getRect(find.text('取消'));
      await pumpUntil(tester, () => fakeTicks.isNotEmpty);
      expect(tester.getRect(find.text('取消')), cancel);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await finishUp(tester);
    });
  });

  group('UT-05 / AC-4 走位时取消、按返回、切走', () {
    Future<void> expectClean(Fakes f) async {
      expect(f.camera.recording, isFalse);
      for (final path in f.camera.files) {
        expect(File(path).existsSync(), isFalse, reason: '临时录像删掉了');
      }
    }

    // 第 7.5 秒：摄像头已经在录、响过 1 声提示音，后面还有 2 声。
    for (final at in [1000, 7500]) {
      testWidgets('走位第 ${at}ms 点"取消"：回到可以开始，没有多余的录像，再录能录完', (tester) async {
        final f = installFakes(tester, walkInSec: 10);
        await tester.pumpWidget(page());
        final t0 = await tapStart(tester);
        await pumpTo(tester, t0, ms(at));
        final cues = fakeCues.length;
        expect(cues, at > 7000 ? 1 : 0);
        await tester.tap(find.text('取消'));
        await tester.pump(ms(20));
        expect(find.text('开始'), findsOneWidget);
        // 一帧一帧走过本来该响后面几声、该数拍的时刻（第三批验收第 7 条：原来从取消后 1 秒
        // 才开始数，该响的已经算进去了）。
        await pumpTo(tester, t0, sec(13));
        expect(fakeCues, hasLength(cues), reason: '取消后提示音不响');
        expect(fakeTicks, isEmpty);
        await expectClean(f);
        await tapStart(tester);
        await pumpUntil(tester, () => f.native.exports.isNotEmpty);
        expect(f.native.exports.first['sourceStartMs'], 10000);
        await finishUp(tester);
      });

      testWidgets('走位第 ${at}ms 切走再回来：停下，没有多余的录像，回来能录完', (tester) async {
        final f = installFakes(tester, walkInSec: 10);
        await tester.pumpWidget(page());
        final t0 = await tapStart(tester);
        await pumpTo(tester, t0, ms(at));
        final binding = tester.binding;
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await tester.pump(sec(1));
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
        await expectClean(f);
        expect(fakeTicks, isEmpty);
        await tapStart(tester);
        await pumpUntil(tester, () => f.native.exports.isNotEmpty);
        await finishUp(tester);
      });

      testWidgets('走位第 ${at}ms 按返回：没有留下录像文件', (tester) async {
        final f = installFakes(tester, walkInSec: 10);
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const RecordPage(
                      videoPath: 'source.mp4',
                      a: Duration(seconds: 10),
                      b: Duration(seconds: 12),
                      speed: 1,
                      mirrored: false,
                      config: beats4,
                      bpm: 120,
                      grid: BeatGrid(bpm: 120),
                    ),
                  ),
                ),
                child: const Text('进入'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('进入'));
        final t0 = await tapStart(tester);
        await pumpTo(tester, t0, ms(at));
        await tester.tap(find.byTooltip('返回'));
        // 退场动画、停录、释放都做完（一下走 12 秒的话，释放链后面的几步排不上）。
        await tester.pump(sec(1));
        expect(find.text('进入'), findsOneWidget);
        await pumpUntil(tester, () => !f.camera.recording);
        await tester.pump(sec(1));
        await expectClean(f);
        expect(fakeTicks, isEmpty);
        await finishUp(tester);
      });
    }
  });

  group('UT-06 / AC-5 摄像头 5 秒还没录上', () {
    testWidgets('6 秒才录上：5 秒时停下提示，一声都没数，那一条停掉删掉；再点"开始"能录完', (tester) async {
      final f = installFakes(tester, walkInSec: 0);
      f.camera.firstFrameDelay = sec(6);
      await tester.pumpWidget(page());
      final t0 = await tapStart(tester);
      await pumpTo(tester, t0, ms(4900));
      expect(find.text('正在打开录像…'), findsOneWidget);
      await pumpTo(tester, t0, ms(5050));
      expect(find.text('正在打开录像…'), findsNothing, reason: '不会一直卡着');
      await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      expect(find.textContaining('摄像头还没准备好'), findsOneWidget);
      expect(fakeTicks, isEmpty, reason: '没录上之前不数拍');
      expect(f.camera.recording, isFalse);
      expect(f.camera.files, isNotEmpty, reason: '晚到的那一条停掉了');
      for (final path in f.camera.files) {
        expect(File(path).existsSync(), isFalse);
      }
      f.camera.firstFrameDelay = ms(300);
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      expect(f.native.exports.first['sourceStartMs'], 10000);
      await finishUp(tester);
    });

    testWidgets('走位 10 秒、摄像头一直不返回：剩 3 秒开始录，再过 5 秒提示；换成正常的能录完', (tester) async {
      final f = installFakes(tester, walkInSec: 10);
      // 真的摄像头关掉要一会儿（第四批验收第 2 条：关掉要 0 毫秒时，释放和新的准备同时到点
      // 的问题查不出来）。
      f.camera
        ..hangStart = true
        ..disposeDelay = ms(300);
      await tester.pumpWidget(page());
      final t0 = await tapStart(tester);
      await pumpTo(tester, t0, ms(10500));
      expect(find.text('正在打开录像…'), findsOneWidget);
      expect(fakeTicks, isEmpty);
      await pumpTo(tester, t0, ms(12050));
      expect(find.text('正在打开录像…'), findsNothing);
      f.camera.hangStart = false;
      await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      expect(find.textContaining('摄像头还没准备好'), findsOneWidget);
      expect(find.textContaining('摄像头还没关掉'), findsNothing);
      expect(fakeTicks, isEmpty);
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await finishUp(tester);
    });
  });

  group('第三批验收的修改（产品经理验收 2c9081a）', () {
    testWidgets('第 2 条：摄像头 5 秒没录上，当场写"正在重新打开"；这时按返回再进来，不再白等一轮', (tester) async {
      final f = installFakes(tester, walkInSec: 0);
      f.camera
        ..hangStart = true
        ..disposeDelay = ms(300);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: nav, home: const Text('练习页')),
      );
      Widget record() => const RecordPage(
        videoPath: 'source.mp4',
        a: Duration(seconds: 10),
        b: Duration(seconds: 12),
        speed: 1,
        mirrored: false,
        config: beats4,
        bpm: 120,
        grid: BeatGrid(bpm: 120),
      );
      nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => record()));
      final t0 = await tapStart(tester);
      await pumpTo(tester, t0, ms(5050));
      expect(find.text('摄像头还没准备好，正在重新打开…'), findsOneWidget);
      // 马上按返回、再进来：旧的摄像头放掉要等"开始录制"最多 10 秒，只等这一轮。
      nav.currentState!.maybePop();
      await tester.pump(sec(1));
      f.camera.hangStart = false;
      nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => record()));
      await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      final ready = msBetween(t0, tester.binding.clock.now());
      expect(ready, lessThan(5000 + 10000 + 2000), reason: '准备好在第 $ready 毫秒');
      expect(find.text('摄像头还没准备好，正在重新打开…'), findsNothing);
      await finishUp(tester);
    });

    testWidgets('第 3 条：走位时连上蓝牙（提前量 0 → 200ms），这一条的滴答声按新的提前', (tester) async {
      final f = installFakes(tester, walkInSec: 10);
      seedRecordLatency(120);
      var lead = 0;
      await tester.pumpWidget(page(leadFn: () => lead));
      final t0 = await tapStart(tester);
      await pumpTo(tester, t0, sec(5));
      lead = 200;
      final src = f.video.source!;
      await pumpUntil(tester, () => src.startedAt != null);
      final heard = fakeTicks.last.at.add(ms(200));
      final one = src.startedAt!; // A 在拍子上，起播点就是第一拍
      expect(
        (one.difference(heard).inMilliseconds - 500).abs(),
        lessThanOrEqualTo(30),
      );
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await finishUp(tester);
    });

    for (final size in const [Size(360, 640), Size(411, 914)]) {
      testWidgets('第 5 条：还没点"开始"时，走位一行在上半屏，说明不超过两行（${size.width.toInt()} 宽）', (
        tester,
      ) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = size;
        addTearDown(tester.view.reset);
        installFakes(tester, walkInSec: 10);
        await tester.pumpWidget(page());
        await waitReady(tester);
        final preview = tester.getRect(find.byType(CameraPreview));
        for (final s in [0, 5, 10, 20]) {
          final r = tester.getRect(find.byKey(ValueKey('record-walk-$s')));
          expect(r.overlaps(preview), isFalse, reason: '走位 $s 秒 $r');
        }
        final hint = find.textContaining('站远点');
        final style = tester.widget<Text>(hint).style;
        final line = (style?.fontSize ?? 14) * (style?.height ?? 1.4);
        expect(tester.getSize(hint).height, lessThanOrEqualTo(line * 2 + 1));
        expect(tester.takeException(), isNull);
        await finishUp(tester);
      });
    }

    testWidgets('第 6 条：走位、数拍时上半屏的底色连按钮那一条也盖上', (tester) async {
      installFakes(tester, walkInSec: 10);
      await tester.pumpWidget(page());
      final t0 = await tapStart(tester);
      await pumpTo(tester, t0, sec(1));
      final overlay = tester.getRect(find.byType(CountdownOverlay));
      final cancel = tester.getRect(
        find.byKey(const ValueKey('record-cancel')),
      );
      final number = tester.getRect(find.text('9'));
      expect(overlay.bottom, greaterThanOrEqualTo(cancel.bottom));
      expect(number.overlaps(cancel), isFalse, reason: '大字让开按钮');
      await finishUp(tester);
    });
  });

  group('每录一条打一行日志（2.6 最后一条）', () {
    /// 把 `debugPrint` 换成记下来，返回记下的 `record take` 那几行。
    List<String> captureTakes() {
      final lines = <String>[];
      final old = debugPrint;
      debugPrint = (String? m, {int? wrapWidth}) {
        if (m != null && m.startsWith('record take')) lines.add(m);
      };
      addTearDown(() => debugPrint = old);
      return lines;
    }

    int field(String line, String name) =>
        int.parse(RegExp('$name=(-?\\d+)').firstMatch(line)!.group(1)!);

    testWidgets('走位 10 秒录完一条：各步的毫秒数、裁掉多少、两边多长、为什么停', (tester) async {
      final lines = captureTakes();
      final f = installFakes(tester, walkInSec: 10);
      f.camera.firstFrameDelay = ms(500);
      f.video.playLatency = ms(150);
      seedRecordLatency(150);
      await tester.pumpWidget(page());
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      expect(lines, hasLength(1));
      final l = lines.single;
      expect(l, contains('reason=b'));
      expect(l, contains('walk=10s'));
      expect((field(l, 'camStart') - 7000).abs(), lessThanOrEqualTo(20));
      expect((field(l, 'camReady') - 7500).abs(), lessThanOrEqualTo(20));
      // 最后一声在走位结束以后；播放命令比走起来早约 150ms；A 点就是起播点。
      final lastTick = field(l, 'lastTick');
      expect(lastTick, greaterThan(10000));
      final started = field(l, 'started');
      expect((started - field(l, 'play') - 150).abs(), lessThanOrEqualTo(20));
      expect((started - lastTick - 500).abs(), lessThanOrEqualTo(30));
      expect(field(l, 'passA'), started);
      // A→B 2 秒、1×；录像开头裁掉的 = 走起来 − 录上，两边都是 2 秒左右。
      expect((field(l, 'source') - 2000).abs(), lessThanOrEqualTo(40));
      // 录像一直录到停（到 B 点以后还要一两帧才停下），比原视频那边长一点。
      expect(field(l, 'recording') - 2000, inInclusiveRange(0, 100));
      expect(
        (field(l, 'trim') - (started - field(l, 'camReady'))).abs(),
        lessThanOrEqualTo(20),
      );
      expect(
        (field(l, 'stop') - started - field(l, 'recording')).abs(),
        lessThanOrEqualTo(1),
      );
      await finishUp(tester);
    });

    testWidgets('走位时取消：打一行 reason=cancel，没走到的写 "-"', (tester) async {
      final lines = captureTakes();
      installFakes(tester, walkInSec: 10);
      await tester.pumpWidget(page());
      final t0 = await tapStart(tester);
      await pumpTo(tester, t0, sec(2));
      await tester.tap(find.text('取消'));
      await tester.pump(sec(1));
      expect(lines, hasLength(1));
      expect(lines.single, contains('reason=cancel'));
      expect(lines.single, contains('camStart=-'));
      expect(lines.single, contains('play=-'));
      await finishUp(tester);
      expect(lines, hasLength(1), reason: '离开时不再打一行');
    });
  });

  group('UT-10 / AC-3 走位、打开录像、数拍时不压预览、不压暗', () {
    for (final size in const [Size(360, 640), Size(411, 914)]) {
      for (final skin in Skin.all) {
        testWidgets(
          '${size.width.toInt()}×${size.height.toInt()} ${skin.id.name}',
          (tester) async {
            tester.view
              ..devicePixelRatio = 1
              ..physicalSize = size;
            addTearDown(tester.view.reset);
            final f = installFakes(tester, walkInSec: 5);
            f.camera.firstFrameDelay = ms(2500);
            await tester.pumpWidget(page(skin: skin));
            final t0 = await tapStart(tester);

            void check(String when) {
              final preview = tester.getRect(find.byType(CameraPreview));
              final things = [
                find.byType(CountdownOverlay),
                find.text('取消'),
                if (find.text('马上开始').evaluate().isNotEmpty) find.text('马上开始'),
              ];
              for (final t in things) {
                expect(t, findsOneWidget, reason: when);
                final r = tester.getRect(t);
                expect(
                  r.overlaps(preview),
                  isFalse,
                  reason: '$when：$t $r 压在预览 $preview 上',
                );
              }
              expect(tester.takeException(), isNull, reason: '$when 没有溢出');
            }

            await pumpTo(tester, t0, ms(500));
            check('走位');
            await tester.tap(find.text('马上开始'));
            await tester.pump(ms(50));
            expect(find.text('正在打开录像…'), findsOneWidget);
            check('正在打开录像');
            await pumpUntil(tester, () => fakeTicks.isNotEmpty);
            await tester.pump();
            check('数拍');
            await pumpUntil(tester, () => f.native.exports.isNotEmpty);
            await finishUp(tester);
          },
        );
      }
    }
  });
}
