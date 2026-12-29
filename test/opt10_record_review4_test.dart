// OPT-10 第四批验收（产品经理验收 a710cd4）要先改的 1～7 条。
//
// 假摄像头和 android_camera_camerax 一样：同一条录像停第二次的那次永远不返回
// （[FakeCamera.doubleStops] 记次数）。假播放器可以中途报错（[FakeVideo.failSource]）。
import 'dart:io';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/test_log.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_media.dart';

Duration ms(num v) => Duration(microseconds: (v * 1000).round());
Duration sec(num v) => Duration(microseconds: (v * 1e6).round());

const beats4 = PracticeConfig(
  countdownType: CountdownType.beats,
  countdownBeats: 4,
);

void seedRecordLatency(int playMs) => resetRecordStartLatency(
  StartLatencyModel()
    ..record(AudioOutput.speaker, StartKind.resume, playMs)
    ..record(AudioOutput.speaker, StartKind.resume, playMs),
);

/// A = 10 秒，B = 14 秒。
RecordPage recordPage({ClickSound? click, MetronomeSettings? metronome}) =>
    RecordPage(
      videoPath: 'source.mp4',
      a: const Duration(seconds: 10),
      b: const Duration(seconds: 14),
      speed: 1,
      mirrored: false,
      config: beats4,
      bpm: 120,
      grid: const BeatGrid(bpm: 120),
      metronome: metronome,
      click: click,
    );

Widget page() => MaterialApp(home: recordPage());

bool shows(String text) => find.textContaining(text).evaluate().isNotEmpty;

Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  Duration limit = const Duration(seconds: 60),
}) async {
  var t = Duration.zero;
  while (!done()) {
    if (t > limit) fail('等了 $limit 还没到');
    await tester.pump(ms(10));
    t += ms(10);
  }
}

Future<void> waitReady(WidgetTester tester) =>
    pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);

Future<void> tapStart(WidgetTester tester) async {
  await waitReady(tester);
  await tester.tap(find.text('开始'));
  await tester.pump();
}

/// 对比页上点"重录"：没保存会先问一次，选"不要了"。
Future<void> retake(WidgetTester tester) async {
  await pumpUntil(tester, () => find.text('重录').evaluate().isNotEmpty);
  await tester.tap(find.text('重录').first);
  for (var i = 0; i < 50; i++) {
    await tester.pump(ms(20));
    if (find.text('不要了').evaluate().isNotEmpty) {
      await tester.tap(find.text('不要了'));
      break;
    }
  }
  await tester.pump(sec(1));
}

Future<void> finishUp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(sec(15));
}

void expectNoLeftovers(FakeCamera camera, {String? keep}) {
  for (final path in camera.files) {
    if (path == keep) continue;
    expect(File(path).existsSync(), isFalse, reason: '$path 删掉了');
  }
}

void main() {
  // 产品经理读 09ff590 时发现：停录成功以后那条还记着，录制页拆掉时释放又拿到它，把交给对比页的
  // 录像删了（合成、改镜像微调后重新合成、"保存我的录像"都会失败）。
  testWidgets('录完进对比页：录制页拆掉以后录像还在，改微调重新合成也在，离开对比页才删', (tester) async {
    final f = installFakes(tester);
    seedRecordLatency(120);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: nav, home: const Text('练习页')),
    );
    nav.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => recordPage()),
    );
    await tapStart(tester);
    await pumpUntil(tester, () => f.native.exports.isNotEmpty);
    await tester.pump(sec(2));
    expect(find.byType(RecordPage), findsNothing, reason: '录制页拆掉了');
    final file = File(f.camera.files.single);
    expect(file.existsSync(), isTrue, reason: '交给对比页的录像还在');
    await tester.tap(find.byTooltip('录像往后挪 0.04 秒'));
    await tester.pump(sec(1));
    await pumpUntil(tester, () => f.native.exports.length >= 2);
    expect(file.existsSync(), isTrue, reason: '重新合成时还在');
    nav.currentState!.maybePop();
    for (var i = 0; i < 50; i++) {
      await tester.pump(ms(20));
      if (find.text('不要了').evaluate().isNotEmpty) {
        await tester.tap(find.text('不要了'));
        break;
      }
    }
    await pumpUntil(tester, () => find.text('练习页').evaluate().isNotEmpty);
    await tester.pump(sec(1));
    expect(file.existsSync(), isFalse, reason: '离开对比页才删');
    await finishUp(tester);
  });

  group('第 1 条：同一条录像只叫停一次', () {
    testWidgets('保存时停录卡 12 秒：超时、重试，之后再录两条都进对比页；晚到的文件删掉', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      f.camera.stopDelay = sec(12);
      await tester.pumpWidget(page());
      await tapStart(tester);
      await pumpUntil(tester, () => shows('保存录像超时了'));
      f.camera.stopDelay = Duration.zero;
      await tester.pump(sec(3)); // 晚到的那条也回来了
      expect(f.camera.doubleStops, 0, reason: '没有停第二次');
      expect(f.camera.disposed, greaterThan(0), reason: '旧摄像头放掉了');
      expectNoLeftovers(f.camera);
      await tester.tap(find.text('重试'));
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.length == 1);
      await retake(tester);
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.length == 2);
      expect(f.camera.doubleStops, 0);
      await finishUp(tester);
    });

    testWidgets('数拍时取消、停录卡 14 秒：10 秒后放掉摄像头重新准备，再录能进对比页', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      await tester.pumpWidget(page());
      await tapStart(tester);
      await pumpUntil(tester, () => fakeTicks.length >= 2);
      f.camera.stopDelay = sec(14);
      await tester.tap(find.text('取消'));
      await tester.pump(sec(1));
      // 停录还没回来：不能出"开始"让人再点（再点就是"已经在录"）。
      await pumpUntil(tester, () => shows('没能停下来'));
      await waitReady(tester);
      f.camera.stopDelay = Duration.zero;
      await tester.pump(sec(5));
      expect(f.camera.doubleStops, 0);
      expectNoLeftovers(f.camera);
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      expect(f.camera.doubleStops, 0);
      await finishUp(tester);
    });

    testWidgets('数拍时取消、停录报错：放掉摄像头重新准备，再录能进对比页', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      await tester.pumpWidget(page());
      await tapStart(tester);
      await pumpUntil(tester, () => fakeTicks.length >= 2);
      f.camera.stopFails = true;
      TestLog.reset();
      await tester.tap(find.text('取消'));
      await pumpUntil(tester, () => shows('没能停下来'));
      expect(
        TestLog.instance.recent(TestLog.error, 5).join(),
        contains('停录没成功'),
      );
      f.camera.stopFails = false;
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await finishUp(tester);
    });

    for (final (name, hang) in [('一直不返回', true), ('报错', false)]) {
      testWidgets('作废（A 点后不到 1 秒点"提前结束"）时停录$name：重新准备，写作废的原因', (tester) async {
        final f = installFakes(tester);
        seedRecordLatency(120);
        await tester.pumpWidget(page());
        await tapStart(tester);
        await pumpUntil(tester, () => find.text('提前结束').evaluate().isNotEmpty);
        await tester.pump(ms(300));
        if (hang) {
          f.camera.stopDelay = const Duration(hours: 1);
        } else {
          f.camera.stopFails = true;
        }
        await tester.tap(find.text('提前结束'));
        await waitReady(tester);
        expect(shows('A 点以后还不到 1 秒'), isTrue);
        expect(f.camera.disposed, greaterThan(0), reason: '这台摄像头放掉了');
        f.camera
          ..stopDelay = Duration.zero
          ..stopFails = false;
        await tapStart(tester);
        await pumpUntil(tester, () => f.native.exports.isNotEmpty);
        expect(f.camera.doubleStops, 0);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(hours: 1));
      });
    }
  });

  testWidgets('取消时停录卡住、马上返回、马上再进来：旧的 8 秒内放掉，新的一页能开始，不写"摄像头还没关掉"', (
    tester,
  ) async {
    final f = installFakes(tester);
    seedRecordLatency(120);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: nav, home: const Text('练习页')),
    );
    nav.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => recordPage()),
    );
    await tapStart(tester);
    await pumpUntil(tester, () => fakeTicks.length >= 2);
    f.camera.stopDelay = const Duration(hours: 1);
    await tester.tap(find.text('取消'));
    await tester.pump(ms(100));
    nav.currentState!.maybePop();
    await tester.pump(ms(500));
    nav.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => recordPage()),
    );
    final t1 = tester.binding.clock.now();
    await pumpUntil(
      tester,
      () => find.text('开始').evaluate().isNotEmpty || shows('摄像头还没关掉'),
    );
    expect(shows('摄像头还没关掉'), isFalse);
    final at = tester.binding.clock.now().difference(t1).inMilliseconds;
    expect(at, lessThan(9000), reason: '第 $at 毫秒');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  });

  testWidgets('第 2 条：摄像头一直录不上（关掉要 300ms）：自己回到"开始"，不写"摄像头还没关掉"', (tester) async {
    final f = installFakes(tester);
    f.camera
      ..hangStart = true
      ..disposeDelay = ms(300);
    await tester.pumpWidget(page());
    await tapStart(tester);
    final t0 = tester.binding.clock.now();
    f.camera.hangStart = false; // 重新打开的那台是好的
    await pumpUntil(
      tester,
      () => find.text('开始').evaluate().isNotEmpty || shows('摄像头还没关掉'),
    );
    expect(shows('摄像头还没关掉'), isFalse);
    expect(shows('摄像头还没准备好'), isTrue);
    final at = tester.binding.clock.now().difference(t0).inMilliseconds;
    expect(at, lessThan(5000 + 4000 + 2000), reason: '第 $at 毫秒');
    await finishUp(tester);
  });

  group('第 3 条：离开再进来不受上一次影响', () {
    testWidgets('原视频打开一直不返回，第 4 秒返回、1 秒后再进来：3 秒内出"开始"，播放器也放掉了', (tester) async {
      final f = installFakes(tester);
      f.video.openNever = true;
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: nav, home: const Text('练习页')),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => recordPage()),
      );
      await tester.pump(sec(4));
      nav.currentState!.maybePop();
      await tester.pump(sec(1));
      expect(f.video.disposedPlayers, greaterThan(0), reason: '建了一半的播放器放掉了');
      f.video.openNever = false;
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => recordPage()),
      );
      final t1 = tester.binding.clock.now();
      await waitReady(tester);
      final at = tester.binding.clock.now().difference(t1).inMilliseconds;
      expect(at, lessThan(3000), reason: '第 $at 毫秒');
      await finishUp(tester);
    });

    testWidgets('上一次的摄像头 3 秒才放完：2 秒后转圈下面写"正在关掉上一次的摄像头…"，放完能开始', (tester) async {
      final f = installFakes(tester);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: nav, home: const Text('练习页')),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => recordPage()),
      );
      await waitReady(tester);
      f.camera.disposeDelay = sec(3.5);
      nav.currentState!.maybePop();
      await tester.pump(ms(500));
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => recordPage()),
      );
      final t1 = tester.binding.clock.now();
      Future<void> stepTo(int msFromPush) => pumpUntil(
        tester,
        () => !tester.binding.clock.now().isBefore(t1.add(ms(msFromPush))),
      );
      await stepTo(1500);
      expect(shows('正在关掉上一次的摄像头'), isFalse);
      await stepTo(2300);
      expect(shows('正在关掉上一次的摄像头'), isTrue);
      await waitReady(tester);
      expect(shows('正在关掉上一次的摄像头'), isFalse);
      await finishUp(tester);
    });
  });

  group('第 4、5 条：原视频的播放器报错', () {
    testWidgets('准备好以后播放器报错，点"开始"：就地重新准备，写"原视频刚才停掉了"，再点能录完', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      await tester.pumpWidget(page());
      await waitReady(tester);
      f.video.failSource();
      await tester.pump();
      TestLog.reset();
      await tester.tap(find.text('开始'));
      await tester.pump(ms(50));
      expect(fakeTicks, isEmpty, reason: '不白数一遍');
      expect(
        TestLog.instance.recent(TestLog.error, 5).join(),
        contains('点"开始"时原视频已经报错'),
      );
      await pumpUntil(tester, () => shows('原视频刚才停掉了'));
      await waitReady(tester);
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await finishUp(tester);
    });

    testWidgets('走位时播放器报错：数完拍不写"可能正在响铃"，重新准备好，再点能录完', (tester) async {
      final f = installFakes(tester, walkInSec: 5);
      seedRecordLatency(120);
      await tester.pumpWidget(page());
      await tapStart(tester);
      await tester.pump(sec(2));
      f.video.failSource();
      await pumpUntil(tester, () => shows('原视频刚才停掉了'));
      expect(shows('可能正在响铃'), isFalse);
      await waitReady(tester);
      expect(f.camera.recording, isFalse);
      expectNoLeftovers(f.camera);
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await finishUp(tester);
    });

    for (final (name, after, kept) in [
      ('还没到 A 点（开播 0.3 秒，提前进入 1 秒）', 0.3, false),
      ('A 点后 0.3 秒', 0.3, false),
      ('第 2 秒', 2.0, true),
    ]) {
      testWidgets('放到$name时报错：${kept ? '进对比页，一直写着"放到一半出错了"' : '作废，重新准备'}', (
        tester,
      ) async {
        final f = installFakes(tester);
        seedRecordLatency(120);
        final leadIn = name.contains('提前进入');
        await tester.pumpWidget(
          MaterialApp(
            home: RecordPage(
              videoPath: 'source.mp4',
              a: sec(10),
              b: sec(14),
              speed: 1,
              mirrored: false,
              config: beats4.copyWith(leadInSeconds: leadIn ? 1 : 0),
              bpm: 120,
              grid: const BeatGrid(bpm: 120),
            ),
          ),
        );
        await tapStart(tester);
        final src = f.video.source!;
        final start = leadIn ? sec(9) : sec(10);
        await pumpUntil(
          tester,
          () => src.playing && src.position >= start + sec(after),
        );
        f.video.failSource();
        if (kept) {
          await pumpUntil(tester, () => f.native.exports.isNotEmpty);
          await tester.pump(ms(300));
          expect(shows('原视频放到一半出错了，只保留了前面这一段'), isTrue);
          final e = f.native.exports.first;
          expect(
            ((e['sourceEndMs']! as int) - 12000).abs(),
            lessThanOrEqualTo(100),
          );
        } else {
          await pumpUntil(tester, () => shows('原视频放到一半出错了，这条作废了'));
          await waitReady(tester);
          expect(f.native.exports, isEmpty);
          expect(f.camera.recording, isFalse);
          await tapStart(tester);
          await pumpUntil(tester, () => f.native.exports.isNotEmpty);
        }
        await finishUp(tester);
      });
    }
  });

  // 产品经理验收 259ea48 必须改的第 3 条：411 宽时标题被截成"录制…"，"录制中"也没靠右。
  testWidgets('离开录制页后 0.2 秒又点进来：竖屏锁还在（旧的一页走了不放开）', (tester) async {
    installFakes(tester);
    final orientations = <List<Object?>>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          orientations.add(List<Object?>.from(call.arguments as List));
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: nav, home: const Text('练习页')),
    );
    nav.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => recordPage()),
    );
    await waitReady(tester);
    nav.currentState!.maybePop();
    await tester.pump(ms(200));
    nav.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => recordPage()),
    );
    await tester.pump(sec(2)); // 旧的一页退场动画放完、dispose
    expect(orientations.last, isNotEmpty, reason: '最后一次设的还是竖屏');
    nav.currentState!.maybePop();
    await tester.pump(sec(2));
    expect(orientations.last, isEmpty, reason: '最后一个录制页走了才放开');
    await finishUp(tester);
  });

  testWidgets('录制时标题不被截，"录制中"靠右', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(411, 914);
    addTearDown(tester.view.reset);
    installFakes(tester);
    seedRecordLatency(120);
    await tester.pumpWidget(page());
    await tapStart(tester);
    await pumpUntil(tester, () => find.text('提前结束').evaluate().isNotEmpty);
    await tester.pump(ms(200));
    final title = tester.renderObject<RenderParagraph>(find.text('录制对比'));
    expect(title.didExceedMaxLines, isFalse, reason: '标题没被省略');
    final badge = tester.getRect(find.byKey(const ValueKey('record-badge')));
    expect(badge.right, greaterThan(411 - 12 - 2), reason: '"录制中"靠右');
    await finishUp(tester);
  });

  testWidgets('走位时原视频已经报错：走位完了不数拍，当场重新打开', (tester) async {
    final f = installFakes(tester, walkInSec: 5);
    seedRecordLatency(120);
    await tester.pumpWidget(page());
    await tapStart(tester);
    await tester.pump(sec(1));
    f.video.failSource();
    await pumpUntil(tester, () => shows('原视频刚才停掉了'));
    expect(fakeTicks, isEmpty, reason: '没有白数一遍拍子');
    await waitReady(tester);
    await finishUp(tester);
  });

  testWidgets('第 6 条：取消以后 0.5 秒内点"走位"不算数，过了再点才改', (tester) async {
    final f = installFakes(tester, walkInSec: 5);
    await tester.pumpWidget(page());
    await tapStart(tester);
    await tester.pump(sec(1));
    await tester.tap(find.text('取消'));
    await tester.pump(ms(100));
    await tester.tap(
      find.byKey(const ValueKey('record-walk-10')),
      warnIfMissed: false,
    );
    await tester.pump();
    bool selected(int s) => tester
        .widget<ChoiceChip>(find.byKey(ValueKey('record-walk-$s')))
        .selected;
    expect(selected(5), isTrue, reason: '取消后马上点的不算');
    await tester.pump(ms(500));
    await tester.tap(find.byKey(const ValueKey('record-walk-10')));
    await tester.pump();
    expect(selected(10), isTrue);
    expect(f.camera.recording, isFalse);
    await finishUp(tester);
  });
}
