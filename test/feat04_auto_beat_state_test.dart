import 'dart:typed_data';

import 'package:dance_coach/beat/beat_detect.dart';
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/store.dart';
import 'package:flutter_test/flutter_test.dart';

/// FEAT-04：识别结果的缓存和"自动识别 / 手动"状态。
void main() {
  const grid = BeatGrid(bpm: 124, downbeat: Duration(milliseconds: 310));

  test('16 位 PCM 转浮点', () {
    final b = ByteData(6)
      ..setInt16(0, 0, Endian.little)
      ..setInt16(2, 16384, Endian.little)
      ..setInt16(4, -32768, Endian.little);
    final f = pcm16ToFloat(b.buffer.asUint8List());
    expect(f, [0, 0.5, -1]);
  });

  test('结果标记和失败提示', () {
    expect(
      detectOutcome(
        const BeatDetection(confidence: DetectConfidence.high, grid: grid),
      ),
      'high',
    );
    expect(
      detectOutcome(
        const BeatDetection(
          confidence: DetectConfidence.low,
          problem: DetectProblem.tempoChange,
        ),
      ),
      'tempoChange',
    );
    expect(detectFailMessage('tempoChange'), contains('中途变速'));
    expect(detectFailMessage('noBeat'), contains('跟着敲'));
  });

  group('TC-09 按视频缓存', () {
    test('识别结果、自动标记、是否提示过核对都存下来', () {
      const s = PracticeState(
        beatGrid: grid,
        beatDetected: 'medium',
        beatAuto: 'medium',
        beatReviewPrompted: true,
      );
      final back = PracticeState.fromJson(s.toJson());
      expect(back.beatGrid, grid);
      expect(back.beatDetected, 'medium');
      expect(back.beatAuto, 'medium');
      expect(back.beatReviewPrompted, isTrue);
    });

    test('识别失败也记下来（不再自动识别），没有网格时没有自动标记', () {
      final back = PracticeState.fromJson(
        const PracticeState(beatDetected: 'noBeat', beatAuto: 'high').toJson(),
      );
      expect(back.beatDetected, 'noBeat');
      expect(back.beatAuto, isNull);
    });

    test('UT-09 旧数据没有这些字段：按手动处理', () {
      final back = PracticeState.fromJson({'beatGrid': grid.toJson()});
      expect(back.beatDetected, isNull);
      expect(back.beatAuto, isNull);
      expect(back.beatReviewPrompted, isFalse);
    });
  });

  group('BeatController', () {
    test('可信度中：换成识别的网格，第一次开节拍器要提示核对，提示过就不再提示', () {
      final c = BeatController()..load(null);
      c.setDetecting(true);
      expect(c.detecting, isTrue);
      c.setDetected('medium', grid: grid);
      expect(c.detecting, isFalse);
      expect(c.grid, grid);
      expect(c.autoConfidence, 'medium');
      expect(c.needsReviewPrompt, isTrue);
      c.markReviewPrompted();
      expect(c.needsReviewPrompt, isFalse);
    });

    test('可信度高不用提示核对', () {
      final c = BeatController()..load(null);
      c.setDetected('high', grid: grid);
      expect(c.needsReviewPrompt, isFalse);
    });

    test('TC-11 用户改过（挪"1"、跟拍）就不再算自动识别', () {
      final c = BeatController()..load(null);
      c.setDetected('medium', grid: grid);
      c.setGrid(moveOneTo(grid, 3));
      expect(c.autoConfidence, isNull);
      expect(c.needsReviewPrompt, isFalse);
      expect(c.detected, 'medium');
    });

    test('失败：不动现在的网格（重新识别没识别出来时保留手动设置）', () {
      final c = BeatController()..load(grid);
      c.setDetected('noBeat');
      expect(c.grid, grid);
      expect(c.autoConfidence, isNull);
      expect(c.detected, 'noBeat');
    });

    test('修订 V4/V7：挂起、进度、超过 5 秒', () {
      final c = BeatController()..load(null);
      c.setDetectProgress(40);
      expect(c.detectProgress, 0, reason: '没在识别时不记进度');
      c.setDetecting(true);
      c.setDetectProgress(40);
      c.setDetectSlow();
      expect(c.detectProgress, 40);
      expect(c.detectSlow, isTrue);
      c.setDetectPending(true);
      expect(c.detecting, isFalse);
      expect(c.detectPending, isTrue);
      expect(c.grid, isNull, reason: '挂起时还没用上');
      c.setDetected('high', grid: grid);
      expect(c.detectPending, isFalse);
      expect(c.grid, grid);
    });

    test('OPT-06 UT-08 识别进度单独通知，不让设置面板整个重建', () {
      final c = BeatController()..load(null);
      c.setDetecting(true);
      var whole = 0, progress = 0;
      c.addListener(() => whole++);
      c.detectProgressListenable.addListener(() => progress++);
      c.setDetectProgress(5);
      c.setDetectProgress(10);
      c.setDetectProgress(10);
      expect(c.detectProgress, 10);
      expect(progress, 2, reason: '进度变了才通知');
      expect(whole, 0, reason: '进度不通知 BeatController 的监听者');
      c.setDetecting(false);
      expect(whole, 1);
      expect(c.detectProgress, 0);
    });

    test('OPT-06 UT-07 取消：不记"识别过"，可以再识别', () {
      final c = BeatController()..load(null);
      c.setDetecting(true);
      c.setDetecting(false);
      expect(c.detected, isNull);
      expect(c.detecting, isFalse);
    });

    test('换视频时载入缓存的状态', () {
      final c = BeatController()
        ..load(
          grid,
          detected: 'high',
          autoConfidence: 'high',
          reviewPrompted: false,
        );
      expect(c.autoConfidence, 'high');
      c.load(null, detected: 'tempoChange', autoConfidence: 'high');
      expect(c.autoConfidence, isNull);
      expect(c.detected, 'tempoChange');
    });
  });
}
