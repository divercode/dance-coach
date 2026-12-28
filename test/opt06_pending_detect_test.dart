import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/pending_detect.dart';
import 'package:flutter_test/flutter_test.dart';

/// OPT-06 U2：播放中识别完先挂起的结果，不能用到别的视频上。
void main() {
  const gridA = BeatGrid(bpm: 100, downbeat: Duration(milliseconds: 250));
  const gridB = BeatGrid(bpm: 128, downbeat: Duration(milliseconds: 400));

  PendingDetect result(String key, BeatGrid grid, {int loop = 2}) =>
      PendingDetect(
        videoKey: key,
        outcome: 'high',
        grid: grid,
        oneUnsure: false,
        manual: false,
        loop: loop,
      );

  test('挂起后还在练这一遍：继续挂着；换到下一遍就取出来，只取一次', () {
    final slot = PendingDetectSlot()..hold(result('A', gridA));
    expect(slot.take(videoKey: 'A', practicing: true, loop: 2), isNull);
    expect(slot.isEmpty, isFalse);
    final p = slot.take(videoKey: 'A', practicing: true, loop: 3);
    expect(p?.grid, gridA);
    expect(slot.isEmpty, isTrue);
    expect(slot.take(videoKey: 'A', practicing: true, loop: 4), isNull);
  });

  test('挂起后停下或暂停：马上取出来', () {
    final slot = PendingDetectSlot()..hold(result('A', gridA));
    expect(slot.take(videoKey: 'A', practicing: false, loop: 2)?.videoKey, 'A');
    expect(slot.isEmpty, isTrue);
  });

  test('U2 挂起后换视频：A 的网格不会给 B，停下、换到下一遍都不会', () {
    for (final practicing in [false, true]) {
      for (final loop in [0, 2, 3]) {
        final slot = PendingDetectSlot()..hold(result('A', gridA));
        expect(
          slot.take(videoKey: 'B', practicing: practicing, loop: loop),
          isNull,
          reason: 'practicing=$practicing loop=$loop',
        );
        // 丢掉，换回 A 也不再用（A 会按自己存的状态重新决定要不要识别）。
        expect(slot.isEmpty, isTrue);
        expect(slot.take(videoKey: 'A', practicing: false, loop: 0), isNull);
      }
    }
  });

  test('U2 还没打开视频（没有 videoKey）时也不会用', () {
    final slot = PendingDetectSlot()..hold(result('A', gridA));
    expect(slot.take(videoKey: null, practicing: false, loop: 0), isNull);
    expect(slot.isEmpty, isTrue);
  });

  test('U2 换视频时清空，之后 B 自己的识别结果照常挂起、取出', () {
    final slot = PendingDetectSlot()
      ..hold(result('A', gridA))
      ..clear();
    expect(slot.isEmpty, isTrue);
    slot.hold(result('B', gridB, loop: 0));
    expect(slot.take(videoKey: 'B', practicing: true, loop: 0), isNull);
    final p = slot.take(videoKey: 'B', practicing: true, loop: 1);
    expect(p?.videoKey, 'B');
    expect(p?.grid, gridB);
  });
}
