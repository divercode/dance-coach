// 产品经理验收 259ea48 必须改的第 1 条：一条停录永远等不到结束信号（Finalize）时，插件里那次
// 等待会跟到下一条的新队列上，抢走下一条的结束信号，之后每一条都"保存录像超时"。
// RecordingCameraX 在开始新的一条之前先掐断旧的等待（immediate），这里直接查这一点。
//
// 插件的 startVideoCapturing 后面要真的相机，测试里会报错，忽略它；只看队列换没换、旧的等待
// 有没有马上结束、新的事件有没有被旧的拿走。
// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:dance_coach/compare/record_files.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('开始新的一条：旧的等待马上结束，不会跟到新队列上抢事件', () async {
    final cam = RecordingCameraX();
    final old = cam.videoRecordingEventStreamQueue;
    // 上一条的停录在等结束信号，永远等不到。
    Object? oldResult;
    final waiting = old.next.then<void>(
      (e) => oldResult = e,
      onError: (Object e) => oldResult = 'ended: $e',
    );
    try {
      await cam
          .startVideoCapturing(const VideoCaptureOptions(1))
          .timeout(const Duration(milliseconds: 200));
    } catch (_) {
      // 没有真的相机，插件后面的步骤报错，不管它。
    }
    expect(
      identical(cam.videoRecordingEventStreamQueue, old),
      isFalse,
      reason: '换了新队列',
    );
    await waiting.timeout(const Duration(seconds: 1));
    expect('$oldResult', startsWith('ended:'), reason: '旧的等待马上报错结束，没拿到事件');
  });
}
