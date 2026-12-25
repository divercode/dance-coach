// OPT-06 TC-09 可重复的性能测试：播放时识别节拍会不会卡画面、要多久。
//
// 用法见 README"性能测试"一节。要用 profile 包跑（debug 包的帧时间没有意义）：
//   flutter drive --profile -d <设备> --driver=test_driver/integration_test.dart \
//     --target=integration_test/perf_tc09_test.dart \
//     --dart-define=PERF_VIDEO=<设备上视频的路径> --dart-define=PERF_RUNS=5
//
// 每轮先"只播放"（基线）再"播放 + 识别"，交替跑 PERF_RUNS 轮，抵消模拟器 / 手机前后快慢的波动。
// 全部通过真实界面操作（按提示文字找按钮），不依赖屏幕坐标。
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:dance_coach/main.dart' as app;
import 'package:dance_coach/store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'perf_stats.dart';

/// 交替跑几轮（每轮一次"只播放"、一次"播放 + 识别"）。
const int kRuns = int.fromEnvironment('PERF_RUNS', defaultValue: 5);

/// "只播放"统计多少秒。默认和模拟器上播放中识别的用时差不多。
const int kBaseSeconds = int.fromEnvironment(
  'PERF_BASE_SECONDS',
  defaultValue: 15,
);

/// 要测的视频（设备上的路径）。不给就用 App 上次打开的视频。
const String kVideo = String.fromEnvironment('PERF_VIDEO');

/// 开始播放后先等几秒再统计（开头几帧和播放器起播有关，和识别无关）。
const Duration kWarmup = Duration(seconds: 3);

Future<void> main() async {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // 和真 App 一样，App 自己要帧就画，不等测试 pump。
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('TC-09 播放时识别的帧和用时', (tester) async {
    final rec = _FrameRecorder()..attach();
    final detect = _DetectWatcher()..attach();
    final runs = <PerfRun>[];
    try {
      if (kVideo.isNotEmpty) await Store.setLastVideoPath(kVideo);
      await app.main();
      await _waitFor(
        tester,
        find.byTooltip('练习设置'),
        const Duration(seconds: 30),
      );
      await _sleep(tester, const Duration(seconds: 6)); // 视频载入
      await _waitDetectIdle(tester);

      for (var i = 1; i <= kRuns; i++) {
        // 设备越跑越慢：单数轮先基线、双数轮先识别，抵消先后顺序带来的偏差。
        final order = i.isOdd ? ['base', 'detect'] : ['detect', 'base'];
        for (final kind in order) {
          final run = kind == 'base'
              ? await _runBase(tester, rec, i)
              : await _runDetect(tester, rec, detect, i);
          print('PERF ${run.line()}');
          runs.add(run);
        }
      }
    } finally {
      rec.detach();
      detect.detach();
    }
    final table = summaryTable(runs);
    print('PERF SUMMARY\n$table');
    binding.reportData = {
      'test': 'TC-09',
      'runs': [for (final r in runs) r.toJson()],
      'baseSeconds': kBaseSeconds,
      'summary': table,
    };
  }, timeout: const Timeout(Duration(minutes: 30)));
}

/// 只播放：从头播放，等 [kWarmup]，统计 [kBaseSeconds] 秒。
Future<PerfRun> _runBase(WidgetTester tester, _FrameRecorder rec, int i) async {
  await _startFromBeginning(tester);
  rec.start();
  await _sleep(tester, Duration(seconds: kBaseSeconds));
  rec.stop();
  await _pause(tester);
  final f = await rec.collect(tester);
  return PerfRun(
    kind: 'base',
    index: i,
    frameMs: f.total,
    windowMs: f.windowMs,
    buildMaxMs: f.buildMax,
    rasterMaxMs: f.rasterMax,
  );
}

/// 播放 + 识别：从头播放，等 [kWarmup]，打开"练习设置"→"自动识别"→确认"识别"，
/// 关掉面板，统计从点"识别"到出结果的帧。
Future<PerfRun> _runDetect(
  WidgetTester tester,
  _FrameRecorder rec,
  _DetectWatcher detect,
  int i,
) async {
  await _startFromBeginning(tester);
  await _tap(tester, find.byTooltip('练习设置'));
  await _sleep(tester, const Duration(milliseconds: 1200));
  final button = find.widgetWithText(OutlinedButton, '自动识别');
  await tester.ensureVisible(button);
  await tester.pump();
  final done = detect.expect();
  final sw = Stopwatch();
  await _tap(tester, button);
  await _sleep(tester, const Duration(milliseconds: 1000));
  // 已有网格时先确认（"重新自动识别？"）。
  final confirm = find.widgetWithText(FilledButton, '识别');
  rec.start();
  sw.start();
  if (confirm.evaluate().isNotEmpty) await _tap(tester, confirm);
  await _sleep(tester, const Duration(milliseconds: 600));
  // 点面板上方的遮罩关掉面板，只留播放页。
  await tester.tapAt(const Offset(200, 120));
  int decodeMs;
  try {
    decodeMs = await done.timeout(const Duration(minutes: 3));
  } finally {
    sw.stop();
    rec.stop();
  }
  await _pause(tester);
  final f = await rec.collect(tester);
  return PerfRun(
    kind: 'detect',
    index: i,
    frameMs: f.total,
    windowMs: f.windowMs,
    buildMaxMs: f.buildMax,
    rasterMaxMs: f.rasterMax,
    detectMs: sw.elapsedMilliseconds,
    decodeMs: decodeMs,
  );
}

/// 从头播放，等到真的在播放（可能先倒计时），再等 [kWarmup]。
Future<void> _startFromBeginning(WidgetTester tester) async {
  final fromStart = find.byTooltip('从头播放');
  await _tap(
    tester,
    fromStart.evaluate().isNotEmpty ? fromStart : find.byTooltip('从 A 点重来'),
  );
  await _waitFor(tester, find.byTooltip('暂停'), const Duration(seconds: 15));
  await _sleep(tester, kWarmup);
}

Future<void> _pause(WidgetTester tester) async {
  final pause = find.byTooltip('暂停');
  if (pause.evaluate().isNotEmpty) await _tap(tester, pause);
  await _sleep(tester, const Duration(seconds: 2));
}

/// 打开视频时可能自动识别（没有网格）：等它做完，免得混进第一轮。
Future<void> _waitDetectIdle(WidgetTester tester) async {
  await _tap(tester, find.byTooltip('练习设置'));
  await _sleep(tester, const Duration(milliseconds: 1200));
  await _waitFor(
    tester,
    find.widgetWithText(OutlinedButton, '自动识别'),
    const Duration(minutes: 2),
  );
  await tester.tapAt(const Offset(200, 120));
  await _sleep(tester, const Duration(seconds: 1));
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  // 识别完会弹提示条（"节拍已识别…核对"），盖住底部按钮，先收起。
  final scaffold = find.byType(Scaffold);
  if (scaffold.evaluate().isNotEmpty) {
    ScaffoldMessenger.of(tester.element(scaffold.first)).clearSnackBars();
    await _sleep(tester, const Duration(milliseconds: 300));
  }
  await tester.tap(f.hitTestable().last);
  await tester.pump();
}

/// 真实时间等待（fullyLive 下画面照常刷新）。
Future<void> _sleep(WidgetTester tester, Duration d) async {
  await Future<void>.delayed(d);
  await tester.pump();
}

Future<void> _waitFor(WidgetTester tester, Finder f, Duration timeout) async {
  final sw = Stopwatch()..start();
  while (f.evaluate().isEmpty) {
    if (sw.elapsed > timeout) {
      final tips = find
          .byType(Tooltip)
          .evaluate()
          .map((e) => (e.widget as Tooltip).message);
      final texts = find
          .byType(Text)
          .evaluate()
          .map((e) => (e.widget as Text).data)
          .take(30);
      throw TimeoutException('等不到 $f；界面上的提示：$tips；文字：$texts', timeout);
    }
    await _sleep(tester, const Duration(milliseconds: 200));
  }
}

/// 收集窗口内的 [FrameTiming]。引擎成批回调（约每秒一次），所以停止后再等一会儿，
/// 再按 vsync 时间筛出窗口里的帧（`Timeline.now` 和 FrameTiming 用的是同一个单调时钟）。
class _FrameRecorder {
  final _all = <FrameTiming>[];
  int? _from, _to;

  void attach() => SchedulerBinding.instance.addTimingsCallback(_onTimings);
  void detach() => SchedulerBinding.instance.removeTimingsCallback(_onTimings);
  void _onTimings(List<FrameTiming> ts) => _all.addAll(ts);

  void start() {
    _all.clear();
    _from = Timeline.now;
    _to = null;
  }

  void stop() => _to = Timeline.now;

  Future<
    ({List<double> total, double windowMs, double buildMax, double rasterMax})
  >
  collect(WidgetTester tester) async {
    await _sleep(tester, const Duration(milliseconds: 1500));
    final inWin = _all.where((t) {
      final v = t.timestampInMicroseconds(FramePhase.vsyncStart);
      return v >= _from! && v <= _to!;
    }).toList();
    double ms(Duration d) => d.inMicroseconds / 1000;
    double maxOf(Iterable<double> xs) => xs.fold(0, (a, b) => a > b ? a : b);
    return (
      total: [for (final t in inWin) ms(t.totalSpan)],
      windowMs: (_to! - _from!) / 1000,
      buildMax: maxOf(inWin.map((t) => ms(t.buildDuration))),
      rasterMax: maxOf(inWin.map((t) => ms(t.rasterDuration))),
    );
  }
}

/// 识别做完时 [BeatDetectService] 会打一行"beat detect: decode XXms"，从这里拿结果。
class _DetectWatcher {
  DebugPrintCallback? _orig;
  Completer<int>? _c;
  static final _done = RegExp(r'beat detect: decode (\d+)ms');

  void attach() {
    _orig = debugPrint;
    debugPrint = (String? m, {int? wrapWidth}) {
      if (m != null) {
        final hit = _done.firstMatch(m);
        if (hit != null && !(_c?.isCompleted ?? true)) {
          _c!.complete(int.parse(hit[1]!));
        } else if (m.contains('beat detect failed') &&
            !(_c?.isCompleted ?? true)) {
          _c!.completeError(StateError(m));
        }
      }
      _orig!(m, wrapWidth: wrapWidth);
    };
  }

  void detach() {
    if (_orig != null) debugPrint = _orig!;
  }

  Future<int> expect() => (_c = Completer<int>()).future;
}
