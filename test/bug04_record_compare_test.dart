// BUG-04 录制对比：录像对准、不丢录像、中途被打断、其他（假摄像头、假播放器、假原生通道）。
import 'dart:io';

import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/compare/compare_math.dart';
import 'package:dance_coach/compare/compare_page.dart';
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_media.dart';

const _a = Duration(seconds: 10);
const _b = Duration(seconds: 14);

Widget _app(Widget home) => MaterialApp(home: home);

RecordPage _recordPage({double speed = 1, Duration b = _b}) => RecordPage(
  videoPath: 'source.mp4',
  a: _a,
  b: b,
  speed: speed,
  mirrored: false,
  config: const PracticeConfig(countdownSeconds: 3, countdownSound: false),
);

/// 打开录制页，点"开始"，走完倒计时，进入录制。
Future<void> _startRecording(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  expect(find.text('开始'), findsOneWidget);
  await tester.tap(find.text('开始'));
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(seconds: 1));
  }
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

void main() {
  tearDown(() => StartLatencyTracker.instance.setOutput(AudioOutput.speaker));

  group('UT-01 录像和原视频对准（AC-1）', () {
    for (final speed in [1.0, 0.5]) {
      for (final ms in [0, 100, 200, 400]) {
        testWidgets('摄像头返回比第一帧晚 ${ms}ms，速度 $speed×', (tester) async {
          final f = installFakes(tester);
          f.camera.returnDelay = Duration(milliseconds: ms);
          await tester.pumpWidget(_app(_recordPage(speed: speed)));
          await _startRecording(tester);
          final source = f.video.source!;
          await _pumpUntil(tester, () => f.native.exports.isNotEmpty);
          final truth = source.startedAt!.difference(f.camera.frame0!);
          final used = Duration(
            milliseconds: f.native.exports.first['recordingStartMs']! as int,
          );
          final err = (used - truth).inMilliseconds.abs();
          // ignore: avoid_print
          print(
            '返回晚 ${ms}ms ×$speed：真实 ${truth.inMilliseconds}ms，用了 '
            '${used.inMilliseconds}ms，差 ${err}ms',
          );
          expect(err, lessThanOrEqualTo(33));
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
}
