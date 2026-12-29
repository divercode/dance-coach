// OPT-10 第四批验收：停录（或开始录制）一直不返回、关摄像头要 300 毫秒时，几种走法都不能误报
// "摄像头还没关掉"：释放最多用 8 秒，新的一页等 10 秒（产品经理在临时副本里写的复现，收进来做回归）。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_media.dart';

Duration ms(num v) => Duration(microseconds: (v * 1000).round());

RecordPage rp() => RecordPage(
  videoPath: 'source.mp4',
  a: const Duration(seconds: 10),
  b: const Duration(seconds: 14),
  speed: 1,
  mirrored: false,
  config: const PracticeConfig(
    countdownType: CountdownType.beats,
    countdownBeats: 4,
  ),
  bpm: 120,
  grid: const BeatGrid(bpm: 120),
);

bool shows(String t) => find.textContaining(t).evaluate().isNotEmpty;

/// pumps until 开始 / an error text; prints how it went.
Future<String> outcome(WidgetTester t, {int maxMs = 60000}) async {
  final t0 = t.binding.clock.now();
  int now() => t.binding.clock.now().difference(t0).inMilliseconds;
  while (now() < maxMs) {
    if (find.text('开始').evaluate().isNotEmpty) return '开始 @${now()}ms';
    if (shows('摄像头还没关掉')) return '摄像头还没关掉 @${now()}ms';
    if (shows('准备失败')) return '准备失败 @${now()}ms';
    if (shows('超时')) return '超时 @${now()}ms';
    await t.pump(ms(20));
  }
  return 'nothing after ${maxMs}ms';
}

void main() {
  Future<GlobalKey<NavigatorState>> open(WidgetTester tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: nav, home: const Text('练习页')),
    );
    nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => rp()));
    for (var i = 0; i < 1000 && find.text('开始').evaluate().isEmpty; i++) {
      await tester.pump(ms(20));
    }
    return nav;
  }

  void model() => resetRecordStartLatency(
    StartLatencyModel()
      ..record(AudioOutput.speaker, StartKind.resume, 120)
      ..record(AudioOutput.speaker, StartKind.resume, 120),
  );

  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 2));
  }

  testWidgets(
    'A cancel while the camera is opening, stop never returns: stay on the page',
    (tester) async {
      final f = installFakes(tester);
      model();
      f.camera
        ..disposeDelay = ms(300)
        ..firstFrameDelay = ms(800);
      await open(tester);
      f.camera.stopDelay = const Duration(hours: 1);
      await tester.tap(find.text('开始'));
      await tester.pump(ms(300));
      await tester.tap(find.text('取消'));
      // the page shows 开始 at once; wait until it re-opens by itself or 20 s
      final seen = <String>[];
      String last = '';
      for (var i = 0; i < 3000; i++) {
        await tester.pump(ms(20));
        final now = find.text('开始').evaluate().isNotEmpty
            ? '开始'
            : shows('摄像头还没关掉')
            ? '摄像头还没关掉'
            : shows('正在重新打开摄像头')
            ? '正在重新打开摄像头'
            : shows('正在关掉上一次')
            ? '正在关掉上一次'
            : '-';
        if (now != last) seen.add('${i * 20}ms $now');
        last = now;
      }
      expect(seen.last, endsWith('开始'), reason: '$seen');
      expect(seen.any((s) => s.contains('还没关掉')), isFalse, reason: '$seen');
      await end(tester);
    },
  );

  testWidgets(
    'B cancel in the count, stop never returns, back after 1 s, enter again after 0.5 s',
    (tester) async {
      final f = installFakes(tester);
      model();
      f.camera.disposeDelay = ms(300);
      final nav = await open(tester);
      await tester.tap(find.text('开始'));
      for (var i = 0; i < 1000 && fakeTicks.length < 2; i++) {
        await tester.pump(ms(20));
      }
      f.camera.stopDelay = const Duration(hours: 1);
      await tester.tap(find.text('取消'));
      await tester.pump(ms(1000));
      nav.currentState!.maybePop();
      await tester.pump(ms(500));
      nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => rp()));
      final t0 = tester.binding.clock.now();
      await tester.pump(ms(20));
      await tester.pump(ms(20));
      for (
        var i = 0;
        i < 200 &&
            find.byType(RecordPage, skipOffstage: false).evaluate().length > 1;
        i++
      ) {
        await tester.pump(ms(20));
      }
      final gone = tester.binding.clock.now().difference(t0).inMilliseconds;
      final r = await outcome(tester);
      expect(gone, lessThan(1000));
      expect(r, startsWith('开始'), reason: r);
      expect(
        int.parse(RegExp(r'@(\d+)').firstMatch(r)!.group(1)!),
        lessThan(9500),
        reason: r,
      );
      await end(tester);
    },
  );

  testWidgets('C start never returns, cancel, back, enter again', (
    tester,
  ) async {
    final f = installFakes(tester);
    model();
    f.camera.disposeDelay = ms(300);
    final nav = await open(tester);
    f.camera.hangStart = true;
    await tester.tap(find.text('开始'));
    await tester.pump(ms(600));
    await tester.tap(find.text('取消'));
    await tester.pump(ms(600));
    f.camera.hangStart = false;
    nav.currentState!.maybePop();
    await tester.pump(ms(500));
    nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => rp()));
    final t0 = tester.binding.clock.now();
    await tester.pump(ms(20));
    await tester.pump(ms(20));
    for (
      var i = 0;
      i < 200 &&
          find.byType(RecordPage, skipOffstage: false).evaluate().length > 1;
      i++
    ) {
      await tester.pump(ms(20));
    }
    final gone = tester.binding.clock.now().difference(t0).inMilliseconds;
    final r = await outcome(tester);
    expect(gone, lessThan(1000));
    expect(r, startsWith('开始'), reason: r);
    expect(
      int.parse(RegExp(r'@(\d+)').firstMatch(r)!.group(1)!),
      lessThan(9500),
      reason: r,
    );
    await end(tester);
  });

  testWidgets(
    'D recording, switch away (stop never returns), come back after 1 s',
    (tester) async {
      final f = installFakes(tester);
      model();
      f.camera.disposeDelay = ms(300);
      await open(tester);
      await tester.tap(find.text('开始'));
      for (var i = 0; i < 2000 && find.text('提前结束').evaluate().isEmpty; i++) {
        await tester.pump(ms(20));
      }
      await tester.pump(ms(1500));
      f.camera.stopDelay = const Duration(hours: 1);
      final b = tester.binding;
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        b.handleAppLifecycleStateChanged(s);
        await tester.pump(ms(10));
      }
      await tester.pump(ms(1000));
      for (final s in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        b.handleAppLifecycleStateChanged(s);
        await tester.pump(ms(10));
      }
      final r = await outcome(tester);
      expect(r, startsWith('开始'), reason: r);
      expect(
        int.parse(RegExp(r'@(\d+)').firstMatch(r)!.group(1)!),
        lessThan(9500),
        reason: r,
      );
      await end(tester);
    },
  );

  testWidgets('D2 recording, loses focus for 0.1 s (stop never returns)', (
    tester,
  ) async {
    final f = installFakes(tester);
    model();
    f.camera.disposeDelay = ms(300);
    await open(tester);
    await tester.tap(find.text('开始'));
    for (var i = 0; i < 2000 && find.text('提前结束').evaluate().isEmpty; i++) {
      await tester.pump(ms(20));
    }
    await tester.pump(ms(1500));
    f.camera.stopDelay = const Duration(hours: 1);
    final b = tester.binding;
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      b.handleAppLifecycleStateChanged(s);
      await tester.pump(ms(10));
    }
    await tester.pump(ms(60));
    for (final s in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      b.handleAppLifecycleStateChanged(s);
      await tester.pump(ms(10));
    }
    final r = await outcome(tester);
    expect(r, startsWith('开始'), reason: r);
    expect(
      int.parse(RegExp(r'@(\d+)').firstMatch(r)!.group(1)!),
      lessThan(9500),
      reason: r,
    );
    await end(tester);
  });

  testWidgets('E saving never returns, retry at once', (tester) async {
    final f = installFakes(tester);
    model();
    f.camera.disposeDelay = ms(300);
    await open(tester);
    await tester.tap(find.text('开始'));
    for (var i = 0; i < 2000 && find.text('提前结束').evaluate().isEmpty; i++) {
      await tester.pump(ms(20));
    }
    f.camera.stopDelay = const Duration(hours: 1);
    for (var i = 0; i < 2000 && !shows('保存录像超时了'); i++) {
      await tester.pump(ms(20));
    }
    await tester.tap(find.text('重试'));
    await tester.pump(ms(20));
    final r = await outcome(tester);
    expect(r, startsWith('开始'), reason: r);
    expect(
      int.parse(RegExp(r'@(\d+)').firstMatch(r)!.group(1)!),
      lessThan(9500),
      reason: r,
    );
    await end(tester);
  });
}
