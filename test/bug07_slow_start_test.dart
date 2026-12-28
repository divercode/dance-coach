// BUG-07 慢速练习，开头半秒还是原来的速度：练习页的播放器接口（VideoPlayerPort）。
//
// 假播放器（test/support/fake_media.dart 的 FakeVideo）和真插件一样：没在播时设的速度
// play() 之后才到"安卓端"；已经缓冲的 0.5 秒按旧速度放完；跳转清掉缓冲；跳到和当前位置
// 同一毫秒时什么都不做。
import 'dart:io';

import 'package:dance_coach/video_port.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player/video_player.dart';

import 'support/fake_media.dart';

const _a = Duration(seconds: 10);

/// 建好控制器和练习页用的接口，停在 [at]。
Future<(VideoPlayerPort, FakePlayer)> _open(
  WidgetTester tester,
  FakeVideo video, {
  Duration at = _a,
}) async {
  final c = VideoPlayerController.file(File('source.mp4'));
  await c.initialize();
  final port = VideoPlayerPort(c);
  if (at != Duration.zero) await port.seekTo(at);
  await tester.pump();
  return (port, video.source!);
}

/// 发了播放命令后，等它真正走起来，再看 1 秒（真实时间）里原视频走了多少毫秒。
Future<int> _movedIn1s(WidgetTester tester, FakePlayer p) async {
  final clock = tester.binding.clock;
  while (p.startedAt == null || clock.now().isBefore(p.startedAt!)) {
    await tester.pump(const Duration(milliseconds: 5));
  }
  final from = p.position;
  await tester.pump(const Duration(seconds: 1));
  return (p.position - from).inMilliseconds;
}

void main() {
  const speeds = [0.25, 0.5, 0.75, 0.9, 1.25, 1.5];

  group('UT-01 停着选好速度再开始：第一刻就是这个速度', () {
    for (final at in [_a, Duration.zero]) {
      for (final s in speeds) {
        testWidgets('$s×${at == Duration.zero ? '，A 点是 0:00（UT-09）' : ''}', (
          tester,
        ) async {
          final f = installFakes(tester);
          final (port, p) = await _open(tester, f.video, at: at);
          await port.setSpeed(s);
          await port.seekTo(at);
          await port.play();
          final moved = await _movedIn1s(tester, p);
          // ignore: avoid_print
          print('$s× A=${at.inSeconds}s：1 秒走了 ${moved}ms');
          expect((moved - 1000 * s).abs(), lessThanOrEqualTo(20));
          await port.pause();
        });
      }
    }
  });

  testWidgets('UT-03 1× 放着暂停，改成 0.5×，继续：从继续那一刻起就是 0.5×', (tester) async {
    final f = installFakes(tester);
    final (port, p) = await _open(tester, f.video);
    await port.play();
    await tester.pump(const Duration(seconds: 2));
    await port.pause();
    await port.setSpeed(0.5);
    await port.play();
    // 继续时就在暂停的位置：跳到同一毫秒不清缓冲，要先跳到旁边再跳回来。
    final at = p.position;
    final moved = await _movedIn1s(tester, p);
    expect((moved - 500).abs(), lessThanOrEqualTo(20));
    expect(
      (p.position - at).inMilliseconds,
      lessThanOrEqualTo(520),
      reason: '没有跳走',
    );
    await port.pause();
  });

  testWidgets('UT-04 停着改两次速度（0.5× → 0.75×）再开始：按最后选的', (tester) async {
    final f = installFakes(tester);
    final (port, p) = await _open(tester, f.video);
    await port.setSpeed(0.5);
    await port.setSpeed(0.75);
    await port.play();
    expect((await _movedIn1s(tester, p) - 750).abs(), lessThanOrEqualTo(20));
    await port.pause();
  });

  testWidgets('UT-06 渐进加速：每遍休息时改速度、跳回 A 点再放，每遍第一刻就是这一遍的速度', (tester) async {
    final f = installFakes(tester);
    final (port, p) = await _open(tester, f.video);
    var s = 0.5;
    for (var loop = 0; loop < 4; loop++) {
      await port.setSpeed(s);
      await port.seekTo(_a);
      await port.play();
      final moved = await _movedIn1s(tester, p);
      expect(
        (moved - 1000 * s).abs(),
        lessThanOrEqualTo(20),
        reason: '第 ${loop + 1} 遍 $s×',
      );
      await port.pause();
      await tester.pump(const Duration(seconds: 2)); // 休息
      s += 0.05;
    }
  });

  testWidgets('UT-07 速度没变，暂停再继续 3 次：不多发跳转命令', (tester) async {
    final f = installFakes(tester);
    final (port, p) = await _open(tester, f.video);
    await port.setSpeed(0.5);
    await port.play();
    await _movedIn1s(tester, p);
    final before = f.video.seekCalls;
    for (var i = 0; i < 3; i++) {
      await port.pause();
      await tester.pump(const Duration(milliseconds: 300));
      await port.play();
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(f.video.seekCalls, before);
    await port.pause();
  });

  testWidgets('播放中改速度：插件马上发到安卓端，之后暂停再继续不多跳', (tester) async {
    final f = installFakes(tester);
    final (port, p) = await _open(tester, f.video);
    await port.play();
    await tester.pump(const Duration(seconds: 1));
    await port.setSpeed(0.5);
    await tester.pump(const Duration(seconds: 2));
    final before = f.video.seekCalls;
    await port.pause();
    await port.play();
    expect(f.video.seekCalls, before);
    expect(p.rate, 0.5);
    await port.pause();
  });
}
