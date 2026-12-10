import 'package:dance_coach/models.dart';
import 'package:dance_coach/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('练习状态可以存取', () async {
    const state = PracticeState(
      a: Duration(milliseconds: 1500),
      b: Duration(milliseconds: 4200),
      config: PracticeConfig(speed: 0.8, restSeconds: 3),
      loopEnabled: false,
      mirrored: false,
      bpm: 128,
    );
    await Store.saveState('k1', state);
    final back = await Store.loadState('k1');
    expect(back, isNotNull);
    expect(back!.a, state.a);
    expect(back.b, state.b);
    expect(back.config.toJson(), state.config.toJson());
    expect(back.loopEnabled, isFalse);
    expect(back.mirrored, isFalse);
    expect(back.bpm, 128);
    expect(await Store.loadState('other'), isNull);
  });

  test('没设 A/B 点时也能存取', () async {
    await Store.saveState('k', const PracticeState());
    final back = await Store.loadState('k');
    expect(back!.a, isNull);
    expect(back.b, isNull);
    expect(back.mirrored, isNull);
  });

  test('默认设置记住倒计时等，但速度总是 1×', () async {
    await Store.saveDefaults(
      const PracticeConfig(speed: 0.6, countdownSeconds: 10),
    );
    final d = await Store.loadDefaults();
    expect(d.speed, 1.0);
    expect(d.countdownSeconds, 10);
  });

  test('删除视频时清掉它的段落和状态', () async {
    final key = Store.videoKey(1000, const Duration(seconds: 30));
    await Store.rememberKey('/v/a.mp4', key);
    await Store.saveSegments(key, const [
      Segment(
        id: '1',
        name: 's',
        a: Duration.zero,
        b: Duration(seconds: 1),
        config: PracticeConfig(),
      ),
    ]);
    await Store.saveState(key, const PracticeState());
    await Store.setLastVideoPath('/v/a.mp4');

    await Store.forgetVideo('/v/a.mp4');
    expect(await Store.loadSegments(key), isEmpty);
    expect(await Store.loadState(key), isNull);
    expect(await Store.lastVideoPath(), isNull);
  });

  test('同一个视频还有别的副本时保留数据', () async {
    final key = Store.videoKey(1000, const Duration(seconds: 30));
    await Store.rememberKey('/v/a.mp4', key);
    await Store.rememberKey('/v/b.mp4', key);
    await Store.saveState(key, const PracticeState());

    await Store.forgetVideo('/v/a.mp4');
    expect(await Store.loadState(key), isNotNull);
    await Store.forgetVideo('/v/b.mp4');
    expect(await Store.loadState(key), isNull);
  });
}
