import 'package:dance_coach/beat/beat_detect_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// OPT-06 TC-09：播放中开始识别前的等待时间。
void main() {
  test('播放 3 秒后手动识别：不等待', () {
    expect(playingDetectDelay(const Duration(seconds: 3)), Duration.zero);
  });

  test('刚开始播放 0.5 秒就识别：只等 1 秒', () {
    expect(
      playingDetectDelay(const Duration(milliseconds: 500)),
      const Duration(seconds: 1),
    );
  });

  test('正好播放 1.5 秒：不等待；刚开始播放：等满 1.5 秒', () {
    expect(playingDetectDelay(kDetectStartDelay), Duration.zero);
    expect(playingDetectDelay(Duration.zero), kDetectStartDelay);
  });

  test('没在播放：不等待（打开视频时的 1.5 秒由调用方另给）', () {
    expect(playingDetectDelay(null), Duration.zero);
  });
}
