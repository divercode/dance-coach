// BUG-06 2.6：没练过的新视频用什么默认设置（UT-11）。
import 'package:dance_coach/models.dart';
import 'package:dance_coach/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/player_harness.dart';

/// 上次练到一半的设置：渐进加速、分解练习开着，其他也都改过。
const used = PracticeConfig(
  speed: 0.6,
  repeatCount: 5,
  restSeconds: 7,
  countdownSeconds: 3,
  countdownTrigger: CountdownTrigger.everyLoop,
  trainerEnabled: true,
  trainerStart: 0.5,
  trainerTarget: 0.9,
  trainerStep: 0.05,
  trainerEveryLoops: 4,
  drillMode: DrillMode.each,
  snapMode: SnapMode.beat,
);

void main() {
  group('UT-11 Store.loadDefaults', () {
    test('从来没存过：倒计时"仅第一遍"，其他是出厂值', () async {
      SharedPreferences.setMockInitialValues({});
      final d = await Store.loadDefaults();
      expect(d.countdownTrigger, CountdownTrigger.firstLoopOnly);
      expect(
        d.copyWith(countdownTrigger: CountdownTrigger.everyLoop).toJson(),
        const PracticeConfig().toJson(),
      );
    });

    test('存档坏了：按没存过处理', () async {
      SharedPreferences.setMockInitialValues({'defaultConfig': '不是 JSON'});
      final d = await Store.loadDefaults();
      expect(d.countdownTrigger, CountdownTrigger.firstLoopOnly);
    });

    test('存过的：速度回到 1.0，渐进加速、分解练习关掉，其余原样', () async {
      SharedPreferences.setMockInitialValues({});
      await Store.saveDefaults(used);
      final d = await Store.loadDefaults();
      expect(d.speed, 1.0);
      expect(d.trainerEnabled, isFalse);
      expect(d.drillMode, DrillMode.off);
      expect(
        d
            .copyWith(
              speed: used.speed,
              trainerEnabled: true,
              drillMode: used.drillMode,
            )
            .toJson(),
        used.toJson(),
      );
    });

    test('旧存档里没有"哪几遍倒计时"这一项：还是每遍都倒', () async {
      SharedPreferences.setMockInitialValues({
        'defaultConfig': '{"speed":0.8,"countdownSeconds":10}',
      });
      final d = await Store.loadDefaults();
      expect(d.countdownTrigger, CountdownTrigger.everyLoop);
      expect(d.countdownSeconds, 10);
    });

    test('PracticeConfig 自己的默认值没变', () {
      expect(
        const PracticeConfig().countdownTrigger,
        CountdownTrigger.everyLoop,
      );
      expect(
        PracticeConfig.fromJson(const {}).toJson(),
        const PracticeConfig().toJson(),
      );
    });

    test('每个视频自己的状态原样保留', () async {
      SharedPreferences.setMockInitialValues({});
      await Store.saveState('k', const PracticeState(config: used));
      expect((await Store.loadState('k'))!.config.toJson(), used.toJson());
    });
  });

  group('UT-11 播放页', () {
    testWidgets('新用户打开第一个视频：倒计时仅第一遍', (tester) async {
      final p = await pumpPlayer(tester, state: null);
      await p.advance(const Duration(seconds: 2)); // 等自动识别节拍跑完
      expect(
        p.engine.config.countdownTrigger,
        CountdownTrigger.firstLoopOnly,
      );
    });

    testWidgets('打开新视频：不带上次的速度、渐进加速、分解练习', (tester) async {
      final p = await pumpPlayer(tester, state: null, defaults: used);
      await p.advance(const Duration(seconds: 2)); // 等自动识别节拍跑完
      final c = p.engine.config;
      expect((c.speed, c.trainerEnabled, c.drillMode), (
        1.0,
        false,
        DrillMode.off,
      ));
      expect(p.engine.currentSpeed, 1.0);
      expect((c.repeatCount, c.restSeconds, c.countdownSeconds), (5, 7, 3));
      expect(c.countdownTrigger, CountdownTrigger.everyLoop);
    });

    testWidgets('练过的视频：自己存的设置原样恢复', (tester) async {
      final p = await pumpPlayer(
        tester,
        state: const PracticeState(config: used, beatDetected: 'silent'),
      );
      expect(p.engine.config.toJson(), used.toJson());
    });
  });
}
