// BUG-04 录制对比：录像对准、不丢录像、中途被打断、其他（假摄像头、假播放器、假原生通道）。
import 'dart:io';

import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/compare/compare_math.dart';
import 'package:dance_coach/compare/compare_page.dart';
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/test_log.dart';
import 'package:dance_coach/video_speed.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_media.dart';

const _a = Duration(seconds: 10);
const _b = Duration(seconds: 14);

Widget _app(Widget home) => MaterialApp(home: home);

RecordPage _recordPage({double speed = 1, Duration b = _b, Duration a = _a}) =>
    RecordPage(
      videoPath: 'source.mp4',
      a: a,
      b: b,
      speed: speed,
      mirrored: false,
      config: const PracticeConfig(countdownSeconds: 3, countdownSound: false),
    );

/// 打开录制页，点"开始"，走完倒计时，进入录制。
Future<void> _startRecording(WidgetTester tester) async {
  await _tapStart(tester);
  // OPT-10：先录上再数拍，数完原视频走起来才进入录制；等到显示"录制中"（原来是固定走 3 秒）。
  for (var i = 0; i < 1000; i++) {
    if (find.textContaining('录制中').evaluate().isNotEmpty) return;
    await tester.pump(const Duration(milliseconds: 20));
  }
  fail('20 秒还没进入录制');
}

/// 等准备好（OPT-10：准备时引擎要跳到起播点、查位置，查位置慢时 0.1 秒还没好），点"开始"。
/// 点完摄像头先开始录（"正在打开录像…"），录上以后才数拍。
Future<void> _tapStart(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 500; i++) {
    if (find.text('开始').evaluate().isNotEmpty) break;
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(find.text('开始'), findsOneWidget);
  await tester.tap(find.text('开始'));
}

/// 一直往前走，直到 [done]（最多 [limit]）。
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  Duration limit = const Duration(seconds: 30),
  Duration step = const Duration(milliseconds: 20),
}) async {
  var t = Duration.zero;
  while (!done()) {
    if (t > limit) fail('等了 $limit 还没到');
    await tester.pump(step);
    t += step;
  }
}

/// 造一条 5 秒的假录像，打开对比页（原视频开播时录像已录 0.3 秒）。
ComparePage _comparePage({Widget Function()? retake}) {
  final file = File(
    '${Directory.systemTemp.path}/fake_cmp_${DateTime.now().microsecondsSinceEpoch}.mp4',
  )..writeAsBytesSync([0]);
  fakeFileDurations[file.absolute.path.replaceAll('\\', '/').toLowerCase()] =
      const Duration(seconds: 5);
  return ComparePage(
    sourcePath: 'source.mp4',
    sourceStart: _a,
    sourceEnd: _a + const Duration(milliseconds: 4700),
    speed: 1,
    sourceMirrored: false,
    recordingPath: file.path,
    recordingLead: const Duration(milliseconds: 300),
    sourceRunUntilStop: const Duration(milliseconds: 4700),
    retake: retake ?? () => const SizedBox(),
  );
}

/// 合成参数里录像从哪开始（毫秒）。
int _recStart(Map<Object?, Object?> export) =>
    export['recordingStartMs']! as int;

/// 画 20 帧、走 2 秒（确认框关掉、页面切换要好几帧）。
Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  tearDown(() => StartLatencyTracker.instance.setOutput(AudioOutput.speaker));

  group('UT-01 录像和原视频对准（AC-1）', () {
    for (final (speed, ms, a) in [
      for (final speed in [1.0, 0.25, 0.5, 0.75, 1.25, 1.5])
        for (final ms in [0, 100, 200, 400]) (speed, ms, _a),
      // A 点是 0:00：播放器打开时就停在 0，"跳到 0"在 Media3 里什么都不做。
      (0.5, 100, Duration.zero),
      (1.5, 100, Duration.zero),
    ]) {
      {
        testWidgets('摄像头返回比第一帧晚 ${ms}ms，速度 $speed×'
            '${a == Duration.zero ? '，A 点在 0:00' : ''}', (tester) async {
          final f = installFakes(tester);
          f.camera.returnDelay = Duration(milliseconds: ms);
          final b = a + Duration(milliseconds: (4000 * speed).round());
          await tester.pumpWidget(_app(_recordPage(speed: speed, b: b, a: a)));
          await _startRecording(tester);
          final source = f.video.source!;
          // 每 20ms 记下原视频真实的位置，最后和合成参数对照。
          final samples = <(DateTime, Duration)>[];
          final clock = tester.binding.clock;
          await _pumpUntil(tester, () {
            samples.add((clock.now(), source.position));
            return f.native.exports.isNotEmpty;
          });
          final e = f.native.exports.first;
          final frame0 = f.camera.frame0!;
          // 录像里的第 [recMs] 毫秒那一刻，原视频真实在哪。
          Duration actualAt(int recMs) {
            final t = frame0.add(Duration(milliseconds: recMs));
            var best = samples.first;
            for (final x in samples) {
              if (!x.$1.isAfter(t)) best = x;
            }
            return best.$2;
          }

          // 合成里录像第 recStart / recEnd 毫秒对着原视频的 srcStart / srcEnd。
          // 差多少（换成真实时间）就是画面错开多少。
          int errMs(String rec, String src) {
            final actual = actualAt(e[rec]! as int);
            return (((e[src]! as int) - actual.inMilliseconds) / speed)
                .round()
                .abs();
          }

          final startErr = errMs('recordingStartMs', 'sourceStartMs');
          final endErr = errMs('recordingEndMs', 'sourceEndMs');
          // ignore: avoid_print
          print('返回晚 ${ms}ms ×$speed：开头差 ${startErr}ms，结尾差 ${endErr}ms');
          // 采样间隔 20ms，再加 1 帧的余量。
          expect(startErr, lessThanOrEqualTo(33));
          expect(endErr, lessThanOrEqualTo(33));
          await tester.pumpWidget(const SizedBox());
        });
      }
    }

    test('倒推不合理时退回旧算法', () {
      const fb = Duration(milliseconds: 300);
      expect(
        recordingLeadFromStop(
          recordingDuration: const Duration(seconds: 5),
          sourceRun: const Duration(milliseconds: 4600),
          fallback: fb,
        ),
        const Duration(milliseconds: 400),
      );
      expect(
        recordingLeadFromStop(
          recordingDuration: const Duration(seconds: 5),
          sourceRun: null,
          fallback: fb,
        ),
        fb,
      );
      // 比旧算法还小：文件时长报少了，不可信。
      expect(
        recordingLeadFromStop(
          recordingDuration: const Duration(seconds: 5),
          sourceRun: const Duration(milliseconds: 4900),
          fallback: fb,
        ),
        fb,
      );
      // 比旧算法大 2 秒以上。
      expect(
        recordingLeadFromStop(
          recordingDuration: const Duration(seconds: 9),
          sourceRun: const Duration(seconds: 5),
          fallback: fb,
        ),
        fb,
      );
    });
  });

  group('UT-02 微调按输出方式记住（AC-2）', () {
    Future<void> openCompare(WidgetTester tester, FakeNative native) async {
      final before = native.exports.length;
      await tester.pumpWidget(_app(_comparePage()));
      await _pumpUntil(tester, () => native.exports.length > before);
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('微调 +0.12 秒后重录：新的对比页一进来就是 +0.12 秒，只合成一次', (tester) async {
      final f = installFakes(tester);
      await openCompare(tester, f.native);
      expect(_recStart(f.native.exports.last), 300);
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byTooltip('录像往前挪 0.04 秒'));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(seconds: 2));
      expect(_recStart(f.native.exports.last), 420);
      expect(find.text('会记住这次的微调，下次录完自动带上'), findsOneWidget);

      // 重录后的新对比页。
      await tester.pumpWidget(const SizedBox());
      final n = f.native.exports.length;
      await openCompare(tester, f.native);
      await tester.pump(const Duration(seconds: 2));
      expect(f.native.exports.length, n + 1, reason: '只合成一次');
      expect(_recStart(f.native.exports.last), 420);
      expect(find.text('+0.12 秒'), findsOneWidget);
      expect(find.text('已沿用上次的 +0.12 秒（外放）'), findsOneWidget);

      // 归零后不再带。
      await tester.tap(find.text('归零'));
      await tester.pump(const Duration(seconds: 2));
      expect(_recStart(f.native.exports.last), 300);
      await tester.pumpWidget(const SizedBox());
      await openCompare(tester, f.native);
      expect(_recStart(f.native.exports.last), 300);
      expect(find.text('归零'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('外放、有线、两个蓝牙设备各记各的', (tester) async {
      final f = installFakes(tester);
      Future<void> setNudge(String output, int steps) async {
        await StartLatencyTracker.instance.setOutput(output);
        await openCompare(tester, f.native);
        final tip = steps > 0 ? '录像往前挪 0.04 秒' : '录像往后挪 0.04 秒';
        for (var i = 0; i < steps.abs(); i++) {
          await tester.tap(find.byTooltip(tip));
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpWidget(const SizedBox());
      }

      await setNudge(AudioOutput.speaker, 1);
      await setNudge(AudioOutput.wired, 2);
      await setNudge('bluetooth:耳机A', 5);
      await setNudge('bluetooth:耳机B', -2);
      for (final (output, ms) in [
        (AudioOutput.speaker, 340),
        (AudioOutput.wired, 380),
        ('bluetooth:耳机A', 500),
        ('bluetooth:耳机B', 220),
      ]) {
        await StartLatencyTracker.instance.setOutput(output);
        await openCompare(tester, f.native);
        expect(_recStart(f.native.exports.last), ms, reason: output);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  group('UT-03 合成失败（AC-3）', () {
    testWidgets('有"重试""重录""保存我的录像"；存录像调了存相册；重试成功后正常播放', (tester) async {
      final f = installFakes(tester);
      f.native.exportError = 'Codec failure';
      final page = _comparePage();
      await tester.pumpWidget(_app(page));
      await _pumpUntil(
        tester,
        () => find.text('没能生成对比视频').evaluate().isNotEmpty,
      );
      expect(
        f.native.exports.length,
        2,
        reason: '1080×1920 失败后降到 720×1280 再试一次',
      );
      // BUG-11 2.3：页面上写一句中文，英文原因进测试记录（OPT-13）。
      expect(
        find.text('这台手机合成时出错了。请点"重试"；还不行就点"保存我的录像"，录像还在。'),
        findsOneWidget,
      );
      expect(find.textContaining('Codec failure'), findsNothing);
      expect(
        TestLog.instance.recent(TestLog.error, 5).join(),
        contains('Codec failure'),
      );
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('重录'), findsOneWidget);

      await tester.tap(find.text('保存我的录像'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(f.native.saved, [page.recordingPath]);

      f.native.exportError = null;
      await tester.tap(find.text('重试'));
      await _pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
      expect(find.text('没能生成对比视频'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('HDR 报错换成看得懂的话', (tester) async {
      final f = installFakes(tester);
      // 真实格式：外层是笼统的错误码和一句话，HDR 在 cause 链里（StackExporter.describe）。
      f.native.exportError = 'ERROR_CODE_VIDEO_FRAME_PROCESSING_FAILED: Video frame processing error ← HDR input is not supported.';
      await tester.pumpWidget(_app(_comparePage()));
      await _pumpUntil(
        tester,
        () => find.text('没能生成对比视频').evaluate().isNotEmpty,
      );
      expect(find.textContaining('原视频是 HDR（高动态范围）格式'), findsOneWidget);
      // 英文原因不接在后面（产品经理验收 2477ae9）。
      expect(find.textContaining('ERROR_CODE'), findsNothing);
      expect(find.textContaining('可以点"保存我的录像"'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('UT-04 没保存时离开要确认（AC-4）', () {
    /// 从一个首页推进对比页，这样有返回键。
    Future<ComparePage> push(WidgetTester tester, FakeNative native) async {
      final page = _comparePage(retake: () => const Text('重录页'));
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: (_) => page)),
              child: const Text('打开'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await _pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
      await tester.pump(const Duration(seconds: 1));
      return page;
    }

    Future<bool> exists(WidgetTester tester, String path) async =>
        (await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return File(path).existsSync();
        }))!;

    testWidgets('按返回：先问；取消后录像还在；不要了才删', (tester) async {
      final f = installFakes(tester);
      final page = await push(tester, f.native);
      expect(find.text('还没保存：离开或重录会删掉这条录像'), findsOneWidget);

      await tester.pageBack();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('这条录像还没保存'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(ComparePage), findsOneWidget);
      expect(await exists(tester, page.recordingPath), isTrue);

      await tester.pageBack();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('不要了'));
      await _frames(tester);
      expect(find.byType(ComparePage), findsNothing);
      expect(find.text('打开'), findsOneWidget);
      expect(await exists(tester, page.recordingPath), isFalse);
    });

    testWidgets('点重录：先问；选"保存录像"存了对比视频再去重录', (tester) async {
      final f = installFakes(tester);
      await push(tester, f.native);
      await tester.tap(find.text('重录'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('取消'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('重录页'), findsNothing);
      expect(f.native.saved, isEmpty);

      await tester.tap(find.text('重录'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('保存录像'));
      await _frames(tester);
      expect(f.native.saved, hasLength(1));
      expect(
        f.native.saved.single,
        contains('compare_'),
        reason: '存的是合成好的对比视频',
      );
      expect(find.text('重录页'), findsOneWidget);
    });

    testWidgets('已经保存过：直接离开，不再问', (tester) async {
      final f = installFakes(tester);
      await push(tester, f.native);
      await tester.tap(find.text('保存到相册'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('保存的视频就是上面播放的这个'), findsOneWidget);
      await tester.pageBack();
      await _frames(tester);
      expect(find.text('这条录像还没保存'), findsNothing);
      expect(find.text('打开'), findsOneWidget);
    });
  });

  testWidgets('窄屏、字号放大 1.3 倍：对比页的"重录"不贴边、不被切', (tester) async {
    installFakes(tester);
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 900),
            textScaler: TextScaler.linear(1.3),
          ),
          child: _comparePage(),
        ),
      ),
    );
    await _pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
    expect(tester.takeException(), isNull);
    final r = tester.getRect(find.text('重录'));
    expect(r.right, lessThanOrEqualTo(320 - 12), reason: '至少留出页面边距');
    expect(r.left, greaterThanOrEqualTo(0));
    await tester.pumpWidget(const SizedBox());
  });

  group('UT-05 录制中原视频停过（AC-5）', () {
    int span(Map<Object?, Object?> e, String a, String b) =>
        (e[b]! as int) - (e[a]! as int);

    testWidgets('第 2 秒停 2.5 秒：停止录制并提示；合成的两路都只到停住之前', (tester) async {
      final f = installFakes(tester);
      f.video.stallAt = _a + const Duration(seconds: 2);
      f.video.stallFor = const Duration(milliseconds: 2500);
      f.video.stallReports = 'paused'; // 来电时系统停了原视频
      await tester.pumpWidget(
        _app(_recordPage(b: _a + const Duration(seconds: 8))),
      );
      await _startRecording(tester);
      await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
      // 停住后 0.1 秒左右就停录，不会录到原视频接着放的那段。
      expect(f.camera.recording, isFalse);
      final e = f.native.exports.first;
      expect(e['sourceStartMs'], 10000);
      expect(
        (span(e, 'sourceStartMs', 'sourceEndMs') - 2000).abs(),
        lessThanOrEqualTo(100),
      );
      expect(
        span(e, 'recordingStartMs', 'recordingEndMs'),
        span(e, 'sourceStartMs', 'sourceEndMs'),
      );
      await _frames(tester);
      // OPT-10 2.4：播放器报停了、不在缓冲，是被系统停的；一直写着，不只闪几秒。
      expect(
        find.text('录到第 2.0 秒时被打断了（来电、闹钟，或者别的 App 出声），只保留了前面这一段'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('第 0.5 秒就停：作废并提示，可以重新开始', (tester) async {
      final f = installFakes(tester);
      f.video.stallAt = _a + const Duration(milliseconds: 500);
      f.video.stallFor = const Duration(seconds: 2);
      await tester.pumpWidget(_app(_recordPage()));
      await _startRecording(tester);
      await _pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      expect(find.textContaining('这条作废了'), findsOneWidget);
      expect(f.camera.recording, isFalse);
      expect(f.native.exports, isEmpty);
      expect(
        File(f.camera.files.single).existsSync(),
        isFalse,
        reason: '临时录像删掉了',
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('50ms 的小卡顿：不打断，照常录到 B 点', (tester) async {
      final f = installFakes(tester);
      f.video.stallAt = _a + const Duration(seconds: 1);
      f.video.stallFor = const Duration(milliseconds: 50);
      await tester.pumpWidget(_app(_recordPage()));
      await _startRecording(tester);
      await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
      final e = f.native.exports.first;
      expect(span(e, 'sourceStartMs', 'sourceEndMs'), greaterThan(3800));
      expect(find.textContaining('只保留了前面这一段'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  test('AC-6 合成时把 HDR 转成普通颜色（检查 StackExporter.kt；安卓端没有单元测试环境）', () {
    final src = File(
      'android/app/src/main/kotlin/com/dancecoach/dance_coach/StackExporter.kt',
    ).readAsStringSync();
    expect(
      RegExp(
        r'Composition\.Builder\([\s\S]*?\.setHdrMode\(\s*Composition\.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL\s*\)[\s\S]*?\.build\(\)',
      ).hasMatch(src),
      isTrue,
    );
  });

  group('1.5 其他（AC-7）', () {
    Future<void> lifecycle(
      WidgetTester tester,
      List<AppLifecycleState> states,
    ) async {
      for (final st in states) {
        tester.binding.handleAppLifecycleStateChanged(st);
        await tester.pump(const Duration(milliseconds: 10));
      }
    }

    testWidgets('UT-06 a 摄像头启动过程中点"取消"：录像被停掉并删除，再点"开始"能正常录', (tester) async {
      final f = installFakes(tester);
      f.camera.firstFrameDelay = const Duration(milliseconds: 800);
      f.camera.returnDelay = const Duration(milliseconds: 400);
      await tester.pumpWidget(_app(_recordPage()));
      // OPT-10：先录上再数拍，摄像头启动就在点"开始"之后（原来在倒计时完了以后）。
      await _tapStart(tester);
      await tester.pump(const Duration(milliseconds: 300));
      // 摄像头还在启动，按钮是"取消"。
      expect(find.text('取消'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await _frames(tester);
      expect(find.text('开始'), findsOneWidget);
      expect(f.camera.recording, isFalse);
      expect(File(f.camera.files.single).existsSync(), isFalse);

      f.camera.firstFrameDelay = const Duration(milliseconds: 60);
      f.camera.returnDelay = Duration.zero;
      await _startRecording(tester);
      await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('UT-07 b 录制中失去焦点、0.1 秒后回来：回到"可以开始"，提示刚才的没保存', (tester) async {
      final f = installFakes(tester);
      f.camera.stopDelay = const Duration(milliseconds: 300);
      await tester.pumpWidget(_app(_recordPage()));
      await _startRecording(tester);
      await tester.pump(const Duration(milliseconds: 500));
      await lifecycle(tester, [AppLifecycleState.inactive]);
      await tester.pump(const Duration(milliseconds: 100));
      await lifecycle(tester, [AppLifecycleState.resumed]);
      await _pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      await _frames(tester);
      expect(find.text('开始'), findsOneWidget);
      expect(find.text('刚才的录制被打断了，没有保存。请重新开始。'), findsOneWidget);
      expect(File(f.camera.files.single).existsSync(), isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('UT-08 c 改了设置后重新合成失败："保存到相册"不能点，提示重试', (tester) async {
      final f = installFakes(tester);
      await tester.pumpWidget(_app(_comparePage()));
      await _pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
      f.native.exportError = 'Codec failure';
      await tester.tap(find.text('原视频镜像'));
      await _frames(tester);
      expect(find.text('按新设置更新画面失败，现在播的还是改之前的'), findsOneWidget);
      final save = find.widgetWithText(FilledButton, '画面没更新，先重试');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);

      f.native.exportError = null;
      await tester.tap(find.text('重试'));
      await _frames(tester);
      final ok = find.widgetWithText(FilledButton, '保存到相册');
      expect(tester.widget<FilledButton>(ok).onPressed, isNotNull);
      expect(f.native.exports.last['sourceMirror'], isTrue, reason: '新设置');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('UT-09 d "正在保存录像"时切后台再回来：录像还在，进入对比页', (tester) async {
      final f = installFakes(tester);
      f.camera.stopDelay = const Duration(milliseconds: 800);
      await tester.pumpWidget(_app(_recordPage()));
      await _startRecording(tester);
      await _pumpUntil(
        tester,
        () => find.text('正在保存录像…').evaluate().isNotEmpty,
      );
      await lifecycle(tester, [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      await tester.pump(const Duration(milliseconds: 300));
      await lifecycle(tester, [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
      expect(f.camera.stops, 1, reason: '没有被切后台再停一次');
      expect(f.native.exports.first['recording'], f.camera.files.single);
      expect(find.text('刚才的录制被打断了，没有保存。请重新开始。'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    for (final front in [true, false]) {
      testWidgets(
        'UT-10 e ${front ? '前置' : '只有后置'}摄像头：录像默认${front ? '' : '不'}镜像',
        (tester) async {
          final f = installFakes(tester, frontCamera: front);
          await tester.pumpWidget(_app(_recordPage()));
          await _startRecording(tester);
          await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
          expect(f.native.exports.first['recordingMirror'], front);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  });

  group('验收修改（ed8957d 的意见）', () {
    testWidgets('第 1 条：applySpeedNow 停着时把速度发到原生端，不会开始播', (tester) async {
      final f = installFakes(tester);
      final c = VideoPlayerController.file(File('source.mp4'));
      await c.initialize();
      await applySpeedNow(c, 0.5, seekTo: _a);
      final p = f.video.source!;
      expect(p.rate, 0.5, reason: '跳转清掉了旧速度的缓冲，新速度已经生效');
      expect(p.startedAt, isNull, reason: '没有为了设速度去播');
      expect(p.position, _a);
      await c.dispose();
    });

    testWidgets('第 1 条（第二轮）：停在 2 秒处改速度、再跳到 2 秒，新速度也生效', (tester) async {
      final f = installFakes(tester);
      final c = VideoPlayerController.file(File('source.mp4'));
      await c.initialize();
      const at = Duration(seconds: 2);
      await c.seekTo(at);
      await applySpeedNow(c, 0.5, seekTo: at);
      final p = f.video.source!;
      expect(p.rate, 0.5, reason: '跳到同一毫秒不清缓冲，要先跳到旁边再跳回来');
      expect(p.position, at);
      // 靠近结尾时往前跳。
      final end = f.video.sourceDuration;
      await c.seekTo(end);
      await applySpeedNow(c, 1.5, seekTo: end);
      expect(p.rate, 1.5);
      expect(p.position, end);
      await c.dispose();
    });

    for (final speed in [1.25, 1.5]) {
      testWidgets('第 2 条：$speed× 没有停顿时第一条就录到 B 点', (tester) async {
        final f = installFakes(tester);
        final b = _a + Duration(milliseconds: (4000 * speed).round());
        await tester.pumpWidget(_app(_recordPage(speed: speed, b: b)));
        await _startRecording(tester);
        await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
        final e = f.native.exports.first;
        expect(
          ((e['sourceEndMs']! as int) -
                  (e['sourceStartMs']! as int) -
                  (b - _a).inMilliseconds)
              .abs(),
          lessThanOrEqualTo(100),
        );
        expect(find.textContaining('只保留了前面这一段'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('第 3 条：倒计时结束前后各 1 秒内每隔 20ms 按返回，再进来录一遍都能正常录完', (tester) async {
      final f = installFakes(tester);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: nav, home: const Text('首页')),
      );
      Future<void> open() async {
        nav.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => _recordPage(b: _a + const Duration(seconds: 1)),
          ),
        );
        await _pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      }

      var done = 0;
      for (var off = -1000; off <= 1000; off += 20) {
        await open();
        await tester.tap(find.text('开始'));
        // 倒计时 3 秒；在结束前后 off 毫秒按返回。
        var t = 0;
        while (t < 3000 + off) {
          final step = (3000 + off - t).clamp(1, 100);
          await tester.pump(Duration(milliseconds: step));
          t += step;
        }
        // 系统返回键（录制页的返回按钮是自己画的）。
        await tester.binding.handlePopRoute();
        await _frames(tester);
        // 不管按在哪一刻，摄像头都要停下来。
        expect(f.camera.recording, isFalse, reason: '按返回在 $off ms：录制没停');
        if (find.text('首页').evaluate().isEmpty) {
          // 已经开始录了（返回被拦住）：按提前结束，进对比页后回首页。
          nav.currentState!.popUntil((r) => r.isFirst);
          await _frames(tester);
        }
        // 再进来录一遍：要正常录完。
        final before = f.native.exports.length;
        await open();
        await _startRecording(tester);
        await _pumpUntil(tester, () => f.native.exports.length > before);
        done++;
        nav.currentState!.popUntil((r) => r.isFirst);
        await _frames(tester);
      }
      expect(done, 101);
      expect(f.camera.recording, isFalse);
    });

    testWidgets('第 4 条：很快切走再切回来，新预览还活着，接着能录', (tester) async {
      final f = installFakes(tester);
      // 关旧摄像头要 0.3 秒；0.05 秒就切回来，新摄像头不等旧的放完就会被一起关掉。
      f.camera.disposeDelay = const Duration(milliseconds: 300);
      f.camera.stopDelay = const Duration(milliseconds: 300);
      await tester.pumpWidget(_app(_recordPage()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await _lifecycle(tester, [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      await tester.pump(const Duration(milliseconds: 50));
      await _lifecycle(tester, [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      await _pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      await _frames(tester);
      expect(find.text('黑屏'), findsNothing);
      expect(f.camera.alive, hasLength(1));
      expect(
        find.byKey(ValueKey('preview-${f.camera.alive.single}')),
        findsOneWidget,
      );
      await _startRecording(tester);
      await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await tester.pumpWidget(const SizedBox());
      await _frames(tester); // 等释放链走完（关摄像头要 0.3 秒）
    });

    testWidgets('第 9 条：摄像头启动时连点"取消""开始"：不会跳过倒计时直接开录', (tester) async {
      final f = installFakes(tester);
      f.camera.firstFrameDelay = const Duration(milliseconds: 800);
      await tester.pumpWidget(_app(_recordPage()));
      // OPT-10：摄像头启动就在点"开始"之后。
      await _tapStart(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('取消'));
      await tester.pump();
      await tester.tap(find.text('开始'));
      await tester.pump(const Duration(milliseconds: 1500));
      // 新的一次还在倒计时，旧的那次启动回来后被停掉了。OPT-10：先录上再数拍，新的一次
      // 数拍时摄像头本来就在录；改成查旧的那条停掉、删掉了（原来查"摄像头没在录"）。
      expect(find.text('取消'), findsOneWidget);
      expect(find.textContaining('录制中'), findsNothing);
      expect(f.camera.stops, 1);
      expect(File(f.camera.files.first).existsSync(), isFalse);
      await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
      expect(find.textContaining('只保留了前面这一段'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('第 9 条：摄像头启动时切走再回来，下一条照常录完', (tester) async {
      final f = installFakes(tester);
      f.camera.firstFrameDelay = const Duration(milliseconds: 600);
      await tester.pumpWidget(_app(_recordPage()));
      // OPT-10：摄像头启动就在点"开始"之后。
      await _tapStart(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await _lifecycle(tester, [AppLifecycleState.inactive]);
      await tester.pump(const Duration(milliseconds: 100));
      await _lifecycle(tester, [AppLifecycleState.resumed]);
      await _pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      await _frames(tester);
      expect(f.camera.recording, isFalse);
      f.camera.firstFrameDelay = const Duration(milliseconds: 60);
      await _startRecording(tester);
      await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
      expect(find.textContaining('只保留了前面这一段'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('第 10 条：摄像头列表还没回来就离开，之后不会自己打开摄像头', (tester) async {
      final f = installFakes(tester);
      f.camera.listDelay = const Duration(milliseconds: 500);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: nav, home: const Text('首页')),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => _recordPage()),
      );
      await tester.pump(const Duration(milliseconds: 100));
      nav.currentState!.pop();
      await _frames(tester);
      expect(f.camera.created, 0);
      expect(f.camera.alive, isEmpty);
    });

    testWidgets('第 11 条：作废后马上点"开始"能进倒计时，提示不挡按钮', (tester) async {
      final f = installFakes(tester);
      f.video.stallAt = _a + const Duration(milliseconds: 500);
      f.video.stallFor = const Duration(seconds: 2);
      await tester.pumpWidget(_app(_recordPage()));
      await _startRecording(tester);
      await _pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      expect(find.textContaining('这条作废了'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      await tester.tap(find.text('开始'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('取消'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      // OPT-10：点"开始"摄像头就开始录了，等它的启动、停录、释放做完。
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('第 6 条：查位置的回包慢 0.15 秒，不会把好好的录像截掉', (tester) async {
      final f = installFakes(tester);
      f.video.positionDelay = const Duration(milliseconds: 150);
      await tester.pumpWidget(_app(_recordPage()));
      await _startRecording(tester);
      await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
      final e = f.native.exports.first;
      expect(
        (e['sourceEndMs']! as int) - (e['sourceStartMs']! as int),
        greaterThan(3800),
      );
      expect(find.textContaining('只保留了前面这一段'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('第 7 条：原视频自己往前跳了 1 秒：停录，截到跳之前', (tester) async {
      final f = installFakes(tester);
      f.video.jumpAt = _a + const Duration(seconds: 2);
      f.video.jumpBy = const Duration(seconds: 1);
      await tester.pumpWidget(
        _app(_recordPage(b: _a + const Duration(seconds: 8))),
      );
      await _startRecording(tester);
      await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
      final e = f.native.exports.first;
      final span = (e['sourceEndMs']! as int) - (e['sourceStartMs']! as int);
      expect((span - 2000).abs(), lessThanOrEqualTo(100));
      await _frames(tester);
      expect(find.textContaining('只保留了前面这一段'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('第 8 条：B 点就是视频结尾，正常放完不算停过', (tester) async {
      final f = installFakes(tester);
      f.video.sourceDuration = _b;
      await tester.pumpWidget(_app(_recordPage()));
      await _startRecording(tester);
      await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
      await _frames(tester);
      expect(find.textContaining('只保留了前面这一段'), findsNothing);
      final e = f.native.exports.first;
      expect(
        (e['sourceEndMs']! as int) - (e['sourceStartMs']! as int),
        greaterThan(3800),
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('第 5 条：合成中改设置：上一次只回一次结果（取消），新的一次正常', (tester) async {
      final f = installFakes(tester);
      f.native.exportDelay = const Duration(seconds: 2);
      await tester.pumpWidget(_app(_comparePage()));
      await _pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
      await tester.tap(find.text('原视频镜像'));
      await tester.pump(const Duration(milliseconds: 900)); // 停手后开始合成
      await tester.tap(find.text('录像镜像'));
      await tester.pump(const Duration(milliseconds: 900)); // 上一次还没合成完，又改了
      await _pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
      expect(f.native.cancels, greaterThanOrEqualTo(1));
      expect(
        f.native.replies.every((n) => n == 1),
        isTrue,
        reason: '${f.native.replies}',
      );
      expect(find.textContaining('失败'), findsNothing);
      expect(f.native.exports.last['recordingMirror'], isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('第 5 条：合成中离开：取消了，只回一次结果', (tester) async {
      final f = installFakes(tester);
      f.native.exportDelay = const Duration(seconds: 3);
      await tester.pumpWidget(_app(_comparePage()));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(const SizedBox());
      await _frames(tester);
      expect(f.native.cancels, 1);
      expect(f.native.replies, [1]);
    });

    testWidgets('第 12 条：存过一次后又改了微调：提示这一版没存，返回要问', (tester) async {
      final f = installFakes(tester);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: nav, home: const Text('首页')),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => _comparePage()),
      );
      await _pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
      await tester.tap(find.text('保存到相册'));
      await _frames(tester);
      expect(find.text('保存的视频就是上面播放的这个'), findsOneWidget);
      await tester.tap(find.byTooltip('录像往前挪 0.04 秒'));
      await _frames(tester);
      expect(find.text('改过之后的这一版还没保存：离开或重录前先存'), findsOneWidget);
      await tester.pageBack();
      await _frames(tester);
      expect(find.text('改过之后的这一版还没保存'), findsOneWidget);
      expect(f.native.saved, hasLength(1));
    });

    testWidgets('第 13 条：正在存的时候按返回：等存完直接离开，只存一份', (tester) async {
      final f = installFakes(tester);
      f.native.saveDelay = const Duration(seconds: 1);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: nav, home: const Text('首页')),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => _comparePage()),
      );
      await _pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
      await tester.tap(find.text('保存到相册'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('正在保存…'), findsWidgets);
      await tester.pageBack();
      await _frames(tester);
      expect(find.text('这条录像还没保存'), findsNothing);
      expect(find.text('首页'), findsOneWidget);
      expect(f.native.saved, hasLength(1));
    });

    testWidgets('第 14 条：重新合成成功但新视频打不开：按失败处理，不能存旧的', (tester) async {
      final f = installFakes(tester);
      await tester.pumpWidget(_app(_comparePage()));
      await _pumpUntil(tester, () => find.text('保存到相册').evaluate().isNotEmpty);
      f.video.failOpen = 'compare_';
      await tester.tap(find.text('原视频镜像'));
      await _frames(tester);
      expect(find.text('按新设置更新画面失败，现在播的还是改之前的'), findsOneWidget);
      final save = find.widgetWithText(FilledButton, '画面没更新，先重试');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });
  group('第二轮：播放器把位置慢慢修正时不算停过', () {
    for (final ms in [-200, -120, -60, 60, 120, 200]) {
      testWidgets('刚开播时位置报偏 ${ms}ms、之后每秒最多修正 10%：录到 B 点，对齐 ≤ 33ms', (
        tester,
      ) async {
        final f = installFakes(tester);
        f.video.correction = Duration(milliseconds: ms);
        final b = _a + Duration(seconds: 6);
        await tester.pumpWidget(_app(_recordPage(b: b)));
        await _startRecording(tester);
        final source = f.video.source!;
        final samples = <(DateTime, Duration)>[];
        final clock = tester.binding.clock;
        await _pumpUntil(tester, () {
          samples.add((clock.now(), source.position));
          return f.native.exports.isNotEmpty ||
              find.textContaining('作废').evaluate().isNotEmpty;
        });
        expect(f.native.exports, isNotEmpty, reason: '第一条作废了');
        final e = f.native.exports.first;
        expect(e['sourceEndMs'], greaterThan(15800), reason: '被截短了');
        await _frames(tester);
        expect(find.textContaining('只保留了前面这一段'), findsNothing);
        // 对齐用的是真实位置（报的位置开头偏了，最后修正对了）。
        Duration actualAt(int recMs) {
          final t = f.camera.frame0!.add(Duration(milliseconds: recMs));
          var best = samples.first;
          for (final x in samples) {
            if (!x.$1.isAfter(t)) best = x;
          }
          return best.$2;
        }

        int err(String rec, String src) =>
            ((e[src]! as int) - actualAt(e[rec]! as int).inMilliseconds).abs();
        final startErr = err('recordingStartMs', 'sourceStartMs');
        final endErr = err('recordingEndMs', 'sourceEndMs');
        // ignore: avoid_print
        print('修正 ${ms}ms：开头差 ${startErr}ms，结尾差 ${endErr}ms');
        expect(startErr, lessThanOrEqualTo(33));
        expect(endErr, lessThanOrEqualTo(33));
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('停 0.15 秒照样查得出来', (tester) async {
      final f = installFakes(tester);
      f.video.stallAt = _a + const Duration(seconds: 2);
      f.video.stallFor = const Duration(milliseconds: 150);
      await tester.pumpWidget(
        _app(_recordPage(b: _a + const Duration(seconds: 8))),
      );
      await _startRecording(tester);
      await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
      final e = f.native.exports.first;
      expect(
        ((e['sourceEndMs']! as int) - (e['sourceStartMs']! as int) - 2000)
            .abs(),
        lessThanOrEqualTo(100),
      );
      await _frames(tester);
      expect(find.textContaining('只保留了前面这一段'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
  group('第二轮：按返回后马上又进来', () {
    testWidgets('倒计时中按返回，隔 0～0.7 秒（每 50ms）再进来：预览都活着，都能录完', (tester) async {
      final f = installFakes(tester);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: nav, home: const Text('首页')),
      );
      Future<void> open() async {
        nav.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => _recordPage(b: _a + const Duration(seconds: 1)),
          ),
        );
        await _pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      }

      for (var gap = 0; gap <= 700; gap += 50) {
        await open();
        await tester.tap(find.text('开始'));
        await tester.pump(const Duration(milliseconds: 1500));
        await tester.binding.handlePopRoute(); // 退场动画放完才 dispose
        if (gap > 0) await tester.pump(Duration(milliseconds: gap));
        final before = f.native.exports.length;
        await open();
        await _frames(tester);
        expect(find.text('黑屏'), findsNothing, reason: '隔 ${gap}ms 再进来，预览黑了');
        expect(f.camera.alive, hasLength(1), reason: '隔 ${gap}ms');
        await _startRecording(tester);
        await _pumpUntil(tester, () => f.native.exports.length > before);
        nav.currentState!.popUntil((r) => r.isFirst);
        await _frames(tester);
      }
    });

    testWidgets('录完去对比页，马上点"重录"：新录制页的预览活着，能录完', (tester) async {
      final f = installFakes(tester);
      await tester.pumpWidget(
        _app(_recordPage(b: _a + const Duration(seconds: 1))),
      );
      await _startRecording(tester);
      await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
      // 对比页一出来就点"重录"、选"不要了"（旧录制页的退场动画还没放完）。
      await _pumpUntil(tester, () => find.text('重录').evaluate().isNotEmpty);
      await tester.tap(find.text('重录'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('不要了'));
      await _pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      await _frames(tester);
      expect(find.text('黑屏'), findsNothing);
      expect(f.camera.alive, hasLength(1));
      final before = f.native.exports.length;
      await _startRecording(tester);
      await _pumpUntil(tester, () => f.native.exports.length > before);
      await tester.pumpWidget(const SizedBox());
      await _frames(tester);
    });

    testWidgets('摄像头打不开：只写中文一句，有"重试"，重试能打开', (tester) async {
      final f = installFakes(tester);
      f.camera.failInit = true;
      await tester.pumpWidget(_app(_recordPage()));
      await _frames(tester);
      expect(find.textContaining('摄像头打不开'), findsOneWidget);
      expect(find.textContaining('Exception'), findsNothing);
      f.camera.failInit = false;
      await tester.tap(find.text('重试'));
      await _pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      await tester.pumpWidget(const SizedBox());
      await _frames(tester);
    });
  });
}

Future<void> _lifecycle(
  WidgetTester tester,
  List<AppLifecycleState> states,
) async {
  for (final st in states) {
    tester.binding.handleAppLifecycleStateChanged(st);
    await tester.pump(const Duration(milliseconds: 10));
  }
}
