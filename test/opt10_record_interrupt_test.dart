// OPT-10 第四批：被打断的原因留在页面上（需求 2.4，UT-11、UT-11c、AC-4、AC-7）。
//
// 假播放器停住的那一段报什么由 [FakeVideo.stallReports] 决定：'paused' 报停了（被系统停的），
// 'buffering' 报缓冲、同时报停，'none' 只是位置不动、照样说在放。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:flutter_test/flutter_test.dart';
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

/// A = 10 秒（120 BPM 的"一"），B = 16 秒。
Widget page() => const MaterialApp(
  home: RecordPage(
    videoPath: 'source.mp4',
    a: Duration(seconds: 10),
    b: Duration(seconds: 16),
    speed: 1,
    mirrored: false,
    config: beats4,
    bpm: 120,
    grid: BeatGrid(bpm: 120),
  ),
);

Future<void> tapStart(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 500; i++) {
    if (find.text('开始').evaluate().isNotEmpty) break;
    await tester.pump(ms(20));
  }
  await tester.tap(find.text('开始'));
  await tester.pump();
}

Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 6000 && !done(); i++) {
    await tester.pump(ms(10));
  }
  expect(done(), isTrue, reason: '60 秒还没到');
}

Future<void> finishUp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(sec(12));
}

const interruptedAt2 = '录到第 2.0 秒时被打断了（来电、闹钟，或者别的 App 出声），只保留了前面这一段';
const busy = '手机太忙，原视频卡了一下，只保留了前面这一段。关掉别的 App 再录一次';

void main() {
  testWidgets('录制页的播放器写明不和别的声音混放', (tester) async {
    final f = installFakes(tester);
    await tester.pumpWidget(page());
    await tapStart(tester);
    expect(f.video.mixWithOthers, isFalse);
    await finishUp(tester);
  });

  group('UT-11 / AC-7 对比页一直写着这一条为什么短', () {
    testWidgets('第 2 秒被系统停住（报停了、不在缓冲）：写"被打断了"，合成完、等 1 分钟都还在', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      f.video.stallAt = sec(12);
      f.video.stallFor = sec(3);
      f.video.stallReports = 'paused';
      await tester.pumpWidget(page());
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await tester.pump(ms(300));
      expect(find.text(interruptedAt2), findsOneWidget);
      expect(find.byKey(const ValueKey('compare-notice')), findsOneWidget);
      // 改过微调、重新合成完也还在（UT-11）。
      await tester.tap(find.byTooltip('录像往后挪 0.04 秒'));
      await tester.pump(sec(1));
      await pumpUntil(tester, () => f.native.exports.length >= 2);
      expect(find.text(interruptedAt2), findsOneWidget, reason: '改过微调以后还在');
      for (var i = 0; i < 60; i++) {
        await tester.pump(sec(1));
      }
      expect(find.text(interruptedAt2), findsOneWidget, reason: '1 分钟后还在');
      await finishUp(tester);
    });

    for (final (name, reports, stall) in [
      ('卡 0.3 秒（没报停）', 'none', 300),
      ('进入缓冲 0.6 秒（同时报停）', 'buffering', 600),
    ]) {
      testWidgets('第 2 秒$name：写"手机太忙"', (tester) async {
        final f = installFakes(tester);
        seedRecordLatency(120);
        f.video.stallAt = sec(12);
        f.video.stallFor = ms(stall);
        f.video.stallReports = reports;
        await tester.pumpWidget(page());
        await tapStart(tester);
        await pumpUntil(tester, () => f.native.exports.isNotEmpty);
        await tester.pump(ms(300));
        expect(find.text(busy), findsOneWidget);
        expect(find.textContaining('被打断了'), findsNothing);
        await finishUp(tester);
      });
    }

    for (final (reports, want) in [
      ('paused', '时被打断了（来电、闹钟，或者别的 App 出声），这条作废了，请重新开始'),
      ('none', '手机太忙，原视频卡了一下，这条作废了。关掉别的 App 再录一次'),
      ('buffering', '手机太忙，原视频卡了一下，这条作废了。关掉别的 App 再录一次'),
    ]) {
      testWidgets('第 0.5 秒停住（$reports）：作废，录制页按钮上面写对应的原因', (tester) async {
        final f = installFakes(tester);
        seedRecordLatency(120);
        f.video.stallAt = sec(10.5);
        f.video.stallFor = sec(3);
        f.video.stallReports = reports;
        await tester.pumpWidget(page());
        await tapStart(tester);
        await pumpUntil(
          tester,
          () => find.textContaining(want).evaluate().isNotEmpty,
        );
        await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
        expect(find.textContaining(want), findsOneWidget);
        // 停在 0.5 秒左右（往下取到 0.1 秒）。
        expect(
          find.textContaining(RegExp(r'^录到第 0\.[45] 秒')),
          findsNWidgets(reports == 'paused' ? 1 : 0),
        );
        expect(f.native.exports, isEmpty, reason: '不进对比页');
        await finishUp(tester);
      });
    }
  });

  testWidgets('360×640、字号 200%、有横条：对比页不溢出，"保存到相册"滚得到', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);
    final f = installFakes(tester);
    seedRecordLatency(120);
    f.video.stallAt = sec(12);
    f.video.stallFor = sec(3);
    f.video.stallReports = 'paused';
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: (page() as MaterialApp).home,
      ),
    );
    await tapStart(tester);
    await pumpUntil(tester, () => f.native.exports.isNotEmpty);
    await tester.pump(sec(1));
    expect(tester.takeException(), isNull, reason: '没有溢出');
    expect(find.byKey(const ValueKey('compare-notice')), findsOneWidget);
    final save = find.text('保存到相册');
    await tester.scrollUntilVisible(
      save,
      100,
      scrollable: find.byType(Scrollable).last,
    );
    expect(tester.getRect(save).bottom, lessThanOrEqualTo(640));
    await finishUp(tester);
  });

  testWidgets('UT-11c 数完拍原视频一直走不起来：作废，写"原视频放不出来"，不写"手机太忙"', (tester) async {
    final f = installFakes(tester);
    seedRecordLatency(120);
    f.video.playLatency = sec(30);
    await tester.pumpWidget(page());
    await tapStart(tester);
    const want = '原视频放不出来，可能正在响铃，或者别的 App 在出声。等停了再开始';
    await pumpUntil(tester, () => find.text(want).evaluate().isNotEmpty);
    await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
    expect(find.textContaining('手机太忙'), findsNothing);
    expect(find.textContaining('录制中'), findsNothing, reason: '不会一直显示"录制中"');
    expect(f.camera.recording, isFalse);
    expect(f.native.exports, isEmpty);
    await finishUp(tester);
  });

  group('AC-4 走位、打开录像、数拍时被切走：回来写"还没开始录"', () {
    // 正在打开录像：摄像头 1.5 秒才录上，第 0.5 秒切走；画面已经动了：播放命令提前发出去、
    // 原视频已经在走、还没到第一拍（起播估 300ms、实际 100ms，等到它真的走起来再切走）。
    for (final (name, walk, at) in [
      ('走位', 10, 2000),
      ('正在打开录像', 0, 500),
      ('数拍', 0, 1000),
      ('画面已经动了', 0, 0),
    ]) {
      testWidgets('$name时切走再回来', (tester) async {
        final f = installFakes(tester, walkInSec: walk);
        seedRecordLatency(name == '画面已经动了' ? 300 : 120);
        if (name == '正在打开录像') f.camera.firstFrameDelay = ms(1500);
        if (name == '画面已经动了') f.video.playLatency = ms(100);
        await tester.pumpWidget(page());
        await tapStart(tester);
        if (name == '画面已经动了') {
          final src = f.video.source!;
          await pumpUntil(
            tester,
            () => src.playing && src.position > sec(10) + ms(20),
          );
          await tester.pump();
        } else {
          await tester.pump(ms(at));
        }
        switch (name) {
          case '正在打开录像':
            expect(find.text('正在打开录像…'), findsOneWidget);
          case '数拍':
            expect(fakeTicks, isNotEmpty, reason: '已经在数拍');
          case '画面已经动了':
            final src = f.video.source!;
            expect(src.playing && src.position > sec(10), isTrue);
            expect(find.text('准备'), findsOneWidget, reason: '还在数拍');
        }
        final binding = tester.binding;
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump(sec(2));
        binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
        expect(find.text('刚才被打断了，还没开始录，请重新开始'), findsOneWidget);
        expect(f.camera.recording, isFalse);
        await finishUp(tester);
      });
    }

    testWidgets('还没点"开始"时切走再回来：不写', (tester) async {
      installFakes(tester);
      await tester.pumpWidget(page());
      await tester.pump();
      for (var i = 0; i < 500; i++) {
        if (find.text('开始').evaluate().isNotEmpty) break;
        await tester.pump(ms(20));
      }
      final binding = tester.binding;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump(sec(1));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      expect(find.textContaining('被打断了'), findsNothing);
      await finishUp(tester);
    });
  });

  group('UT-12 / AC-8 准备不能一直转圈（2.5）', () {
    Future<void> waitText(WidgetTester tester, String text) => pumpUntil(
      tester,
      () => find.textContaining(text).evaluate().isNotEmpty,
    );

    testWidgets('原视频打开一直不返回：10 秒后"准备失败"，摄像头放掉；换成正常的点"重试"能录完', (tester) async {
      final f = installFakes(tester);
      f.video.openNever = true;
      seedRecordLatency(120);
      await tester.pumpWidget(page());
      final t0 = tester.binding.clock.now();
      await waitText(tester, '准备失败');
      final at = tester.binding.clock.now().difference(t0).inMilliseconds;
      expect(at, inInclusiveRange(10000, 10500), reason: '第 $at 毫秒');
      expect(find.text('重试'), findsOneWidget);
      await tester.pump(sec(1));
      expect(f.camera.disposed, greaterThan(0), reason: '建了一半的摄像头放掉了');
      expect(f.video.disposedPlayers, greaterThan(0), reason: '建了一半的播放器也放掉了');
      f.video.openNever = false;
      await tester.tap(find.text('重试'));
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await finishUp(tester);
    });

    testWidgets('摄像头初始化一直不返回：10 秒后"准备失败"；点"重试"10 秒内能开始，或者写着"摄像头还没关掉"', (
      tester,
    ) async {
      final f = installFakes(tester);
      f.camera.initNever = true;
      await tester.pumpWidget(page());
      await waitText(tester, '准备失败');
      f.camera.initNever = false;
      await tester.tap(find.text('重试'));
      final t1 = tester.binding.clock.now();
      await pumpUntil(
        tester,
        () =>
            find.text('开始').evaluate().isNotEmpty ||
            find.textContaining('摄像头还没关掉').evaluate().isNotEmpty,
      );
      final at = tester.binding.clock.now().difference(t1).inMilliseconds;
      expect(at, lessThanOrEqualTo(10500), reason: '第 $at 毫秒有说明');
      await finishUp(tester);
    });

    testWidgets('权限弹窗开着 30 秒（App 不在最前面）再回来：不算超时，接着能录完', (tester) async {
      final f = installFakes(tester);
      f.camera.initDelay = sec(31);
      seedRecordLatency(120);
      await tester.pumpWidget(page());
      await tester.pump(ms(100));
      final binding = tester.binding;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      for (var i = 0; i < 300; i++) {
        await tester.pump(ms(100));
      }
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      expect(find.textContaining('准备失败'), findsNothing);
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await finishUp(tester);
    });

    testWidgets('上一页的摄像头 12 秒才放完：10 秒时写"摄像头还没关掉"', (tester) async {
      final f = installFakes(tester);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: nav, home: const Text('练习页')),
      );
      // 直接推录制页（和练习页一样），按返回时它会先在释放链上占位。
      Route<void> route() => MaterialPageRoute<void>(
        builder: (_) => (page() as MaterialApp).home!,
      );
      nav.currentState!.push(route());
      await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      f.camera.disposeDelay = sec(12);
      nav.currentState!.maybePop();
      await tester.pump(sec(1));
      nav.currentState!.push(route());
      final t1 = tester.binding.clock.now();
      await waitText(tester, '摄像头还没关掉');
      final at = tester.binding.clock.now().difference(t1).inMilliseconds;
      expect(at, lessThanOrEqualTo(10500), reason: '第 $at 毫秒');
      expect(find.text('重试'), findsOneWidget);
      // 旧的放完了，点"重试"能开始。
      f.camera.disposeDelay = Duration.zero;
      await tester.pump(sec(3));
      await tester.tap(find.text('重试'));
      await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      await finishUp(tester);
    });

    testWidgets('停录超时：摄像头放掉，点"重试"重新准备，能接着录', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      f.camera.stopDelay = sec(11);
      await tester.pumpWidget(page());
      await tapStart(tester);
      await waitText(tester, '保存录像超时了');
      expect(find.text('重试'), findsOneWidget);
      f.camera.stopDelay = Duration.zero;
      await tester.pump(sec(12));
      await tester.tap(find.text('重试'));
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await finishUp(tester);
    });
  });
}
