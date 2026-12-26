// FEAT-06 放大的位置、全屏大字开关的存取（测试文档 UT-07）。

import 'dart:convert';

import 'package:dance_coach/models.dart';
import 'package:dance_coach/store.dart';
import 'package:dance_coach/ui/view_framing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const framing = Framing(cx: 0.31, cy: 0.62, scale: 2.4);

  group('放大的位置', () {
    test('按视频存取，互不影响', () async {
      const other = Framing(cx: 0.8, cy: 0.5, scale: 1.5);
      await Store.saveState('k1', const PracticeState(framing: framing));
      await Store.saveState('k2', const PracticeState(framing: other));
      await Store.saveState('k3', const PracticeState());
      expect((await Store.loadState('k1'))!.framing, framing);
      expect((await Store.loadState('k2'))!.framing, other);
      expect((await Store.loadState('k3'))!.framing, isNull);
    });

    test('没有放大时不写这个字段，恢复原始大小以后再存就没了', () async {
      expect(const PracticeState().toJson(), isNot(contains('framing')));
      await Store.saveState('k', const PracticeState(framing: framing));
      await Store.saveState('k', const PracticeState());
      expect((await Store.loadState('k'))!.framing, isNull);
    });

    test('旧存档没有这个字段，按没有放大', () {
      final old = PracticeState.fromJson({
        'aMs': 1500,
        'bMs': 4200,
        'config': const PracticeConfig(speed: 0.8).toJson(),
        'loop': true,
        'mirrored': true,
      });
      expect(old.framing, isNull);
      expect(old.a, const Duration(milliseconds: 1500));
      expect(old.mirrored, isTrue);
    });

    test('字段坏了只当没有放大，别的照常恢复', () {
      final good = const PracticeState(
        a: Duration(milliseconds: 1500),
        b: Duration(milliseconds: 4200),
        config: PracticeConfig(speed: 0.8),
        mirrored: true,
        bpm: 128,
        framing: framing,
      ).toJson();
      for (final bad in <Object?>[
        null,
        '放大',
        2.4,
        true,
        <Object?>[0.5, 0.5, 2],
        <String, Object?>{},
        {'cx': 0.5, 'cy': 0.5},
        {'cx': '0.5', 'cy': 0.5, 'scale': 2},
        {'cx': null, 'cy': 0.5, 'scale': 2},
        {'cx': 0.5, 'cy': -3, 'scale': 2},
        {'cx': 0.5, 'cy': 0.5, 'scale': 0},
        {'cx': 0.5, 'cy': 0.5, 'scale': 99},
      ]) {
        // 真的过一遍 JSON，和读存档时的类型一样。
        final json = jsonDecode(jsonEncode({...good, 'framing': bad}));
        final s = PracticeState.fromJson(json as Map<String, Object?>);
        expect(s.framing, isNull, reason: '$bad');
        expect(s.a, const Duration(milliseconds: 1500), reason: '$bad');
        expect(s.b, const Duration(milliseconds: 4200));
        expect(s.config.speed, 0.8);
        expect(s.mirrored, isTrue);
        expect(s.bpm, 128);
      }
    });

    test('删除视频时一起删掉', () async {
      final key = Store.videoKey(1000, const Duration(seconds: 30));
      await Store.rememberKey('/v/a.mp4', key);
      await Store.saveState(key, const PracticeState(framing: framing));
      await Store.forgetVideo('/v/a.mp4');
      expect(await Store.loadState(key), isNull);
      // 存储里也不剩，重新导入同一个视频时不会又放大。
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), isEmpty);
    });
  });

  test('全屏大字默认关，开关能存取', () async {
    expect(await Store.loadBigBoard(), isFalse);
    await Store.saveBigBoard(true);
    expect(await Store.loadBigBoard(), isTrue);
    await Store.saveBigBoard(false);
    expect(await Store.loadBigBoard(), isFalse);
  });
}
