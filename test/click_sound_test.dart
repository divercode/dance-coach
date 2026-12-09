import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// BUG-02：节拍器声音载入、失败提示、重试和换发声方式。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dance_coach/test_click');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;

  /// [load] 决定每次 clickLoad 的结果；[play] 决定每次 clickPlay 的返回值。
  void mock({
    required Map<String, Object?> Function(String mode) load,
    bool Function()? play,
  }) {
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'clickLoad':
          final mode = (call.arguments as Map)['mode'] as String;
          return load(mode);
        case 'clickPlay':
          return play?.call() ?? true;
      }
      return null;
    });
  }

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  List<String> loadModes() => [
    for (final c in calls)
      if (c.method == 'clickLoad') (c.arguments as Map)['mode'] as String,
  ];

  test('SoundPool 正常时直接用它，传的是三段声音数据', () async {
    mock(load: (m) => {'ok': true, 'engine': m});
    final s = ClickSound(channel: channel);
    await s.init();
    expect(s.status, ClickStatus.ready);
    expect(s.engine, 'pool');
    final args = calls.single.arguments as Map;
    expect((args['wavs'] as List).length, 3);
    expect((args['wavs'] as List).first, isA<Uint8List>());
  });

  test('SoundPool 载入失败：重试一次，再换 AudioTrack', () async {
    mock(
      load: (m) => m == 'pool'
          ? {'ok': false, 'engine': m, 'detail': '载入超时'}
          : {'ok': true, 'engine': m},
    );
    final s = ClickSound(channel: channel);
    await s.init();
    expect(loadModes(), ['pool', 'pool', 'track']);
    expect(s.status, ClickStatus.ready);
    expect(s.engine, 'track');
    expect(s.error, contains('载入超时'));
  });

  test('兼容发声：先用 AudioTrack', () async {
    mock(load: (m) => {'ok': true, 'engine': m});
    final s = ClickSound(channel: channel);
    await s.init(compat: true);
    expect(loadModes(), ['track']);
    expect(s.engine, 'track');
  });

  test('都载入失败：状态为失败，试听返回 false 并先重新载入', () async {
    mock(load: (m) => {'ok': false, 'engine': m, 'detail': 'x'});
    final s = ClickSound(channel: channel);
    await s.init();
    expect(s.status, ClickStatus.failed);
    expect(loadModes(), ['pool', 'pool', 'track', 'track']);
    calls.clear();
    expect(await s.preview(1, gap: Duration.zero), isFalse);
    expect(loadModes(), isNotEmpty); // 试听前又试着载入了一次
    expect(ClickSound.failedMessage, contains('请重启 App'));
  });

  test('原生端抛异常也算失败，不会一直卡在载入中', () async {
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      throw PlatformException(code: 'ERR');
    });
    final s = ClickSound(channel: channel);
    await s.init();
    expect(s.status, ClickStatus.failed);
  });

  test('试听按顺序响重音、次重音、轻音', () async {
    mock(load: (m) => {'ok': true, 'engine': m});
    final s = ClickSound(channel: channel);
    await s.init();
    calls.clear();
    expect(await s.preview(0.5, gap: Duration.zero), isTrue);
    final plays = calls.where((c) => c.method == 'clickPlay').toList();
    expect([for (final c in plays) (c.arguments as Map)['level']], [0, 1, 2]);
    expect((plays.first.arguments as Map)['volume'], 0.5);
  });

  test('播放连续失败两次：自动重新载入', () async {
    var playOk = false;
    mock(load: (m) => {'ok': true, 'engine': m}, play: () => playOk);
    final s = ClickSound(channel: channel);
    await s.init();
    calls.clear();
    s.play(ClickLevel.strong, 1);
    await pumpEventQueue();
    expect(loadModes(), isEmpty);
    s.play(ClickLevel.weak, 1);
    await pumpEventQueue();
    expect(loadModes(), ['pool']);
    playOk = true;
    expect(s.status, ClickStatus.ready);
  });
}
