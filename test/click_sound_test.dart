import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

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

  test('SoundPool 正常时直接用它，传的是三种嗒嗒声加十段报数', () async {
    mock(load: (m) => {'ok': true, 'engine': m});
    final s = ClickSound(channel: channel);
    await s.init();
    expect(s.status, ClickStatus.ready);
    expect(s.engine, 'pool');
    expect(s.hasVoice, isTrue);
    final args =
        calls.firstWhere((c) => c.method == 'clickLoad').arguments as Map;
    final wavs = (args['wavs'] as List).cast<Uint8List>();
    expect(wavs.length, 3 + ClickSound.voiceAssets.length);
    // 都是 44.1kHz（报数素材 22050Hz，载入时转换）。
    for (final w in wavs) {
      expect(ByteData.sublistView(w).getUint32(24, Endian.little), 44100);
    }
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

  List<Map> plays() => [
    for (final c in calls)
      if (c.method == 'clickPlay') c.arguments as Map,
  ];

  test('嗒嗒声：试听按顺序响重音、次重音、轻音', () async {
    mock(load: (m) => {'ok': true, 'engine': m});
    final s = ClickSound(channel: channel)..setSound(MetronomeSound.click);
    await s.init();
    calls.clear();
    expect(await s.preview(0.5, gap: Duration.zero), isTrue);
    expect([for (final p in plays()) p['level']], [0, 1, 2]);
    expect(plays().first['volume'], 0.5);
    expect(plays().every((p) => p['cut'] == false), isTrue);
  });

  test('FEAT-02 报数：试听念"一二三四"，"一"用重音版', () async {
    mock(load: (m) => {'ok': true, 'engine': m});
    final s = ClickSound(channel: channel);
    await s.init();
    calls.clear();
    expect(await s.preview(1, gap: Duration.zero), isTrue);
    expect([for (final p in plays()) p['level']], [11, 4, 5, 6]);
    expect(plays().every((p) => p['cut'] == true), isTrue);
  });

  test('FEAT-02 报数：每拍按拍号选声音，可切回嗒嗒声', () async {
    mock(load: (m) => {'ok': true, 'engine': m});
    final s = ClickSound(channel: channel);
    await s.init();
    calls.clear();
    s.play(ClickLevel.strong, 1, 1);
    s.play(ClickLevel.weak, 1, 3);
    s.play(ClickLevel.medium, 1, 5);
    s.play(ClickLevel.weak, 1, 8);
    s.setSound(MetronomeSound.click);
    s.play(ClickLevel.weak, 1, 8);
    await pumpEventQueue();
    expect([for (final p in plays()) p['level']], [11, 5, 12, 10, 2]);
    expect(loadModes(), isEmpty); // 切换声音不用重新载入
  });

  test('FEAT-02 报数素材载不进：退回嗒嗒声，节拍器照样能用', () async {
    mock(load: (m) => {'ok': true, 'engine': m});
    final s = ClickSound(
      channel: channel,
      voiceLoader: () async => throw Exception('缺文件'),
    );
    await s.init();
    expect(s.status, ClickStatus.ready);
    expect(s.hasVoice, isFalse);
    expect(s.sound, MetronomeSound.voice);
    expect(s.effectiveSound, MetronomeSound.click);
    expect(
      ((calls.firstWhere((c) => c.method == 'clickLoad').arguments
                  as Map)['wavs']
              as List)
          .length,
      3,
    );
    calls.clear();
    s.play(ClickLevel.strong, 1, 1);
    await pumpEventQueue();
    expect(plays().single['level'], 0);
  });

  test('FEAT-02 声音编号', () {
    const v = MetronomeSound.voice;
    expect(ClickSound.indexFor(v, 1, ClickLevel.strong), 11); // a1
    expect(ClickSound.indexFor(v, 5, ClickLevel.medium), 12); // a5
    expect(ClickSound.indexFor(v, 5, ClickLevel.weak), 7); // 只有"1"重音时的"五"
    for (var n = 2; n <= 8; n++) {
      expect(ClickSound.indexFor(v, n, ClickLevel.weak), 2 + n);
    }
    const c = MetronomeSound.click;
    expect(ClickSound.indexFor(c, 1, ClickLevel.strong), 0);
    expect(ClickSound.indexFor(c, 5, ClickLevel.medium), 1);
    expect(ClickSound.indexFor(c, 3, ClickLevel.weak), 2);
  });

  test('FEAT-02 采样率转换：22050Hz 转 44.1kHz，长度翻倍，形状不变', () {
    final src = ByteData(44 + 4 * 2)..setUint32(24, 22050, Endian.little);
    for (final (i, v) in [0, 1000, -1000, 500].indexed) {
      src.setInt16(44 + i * 2, v, Endian.little);
    }
    final out = ClickSound.resampleWav(src.buffer.asUint8List());
    final d = ByteData.sublistView(out);
    expect(d.getUint32(24, Endian.little), 44100);
    expect((out.length - 44) ~/ 2, 8);
    final samples = [
      for (var i = 0; i < 8; i++) d.getInt16(44 + i * 2, Endian.little),
    ];
    expect(samples, [0, 500, 1000, 0, -1000, -250, 500, 500]);
  });

  test('FEAT-02 报数素材：10 个文件，每个不超过 250ms，合计不超过 500KB', () {
    var total = 0;
    for (final name in ClickSound.voiceAssets) {
      final bytes = File('assets/voice/$name.wav').readAsBytesSync();
      final d = ByteData.sublistView(bytes);
      final rate = d.getUint32(24, Endian.little);
      expect(d.getUint16(22, Endian.little), 1, reason: '$name 单声道');
      expect(d.getUint16(34, Endian.little), 16, reason: '$name 16 位');
      final ms = (bytes.length - 44) / 2 / rate * 1000;
      expect(ms, lessThanOrEqualTo(250), reason: name);
      // 起音就在文件开头（需求 3.4）：前 5ms 内就有声音。
      final head = [
        for (var i = 0; i < rate * 5 ~/ 1000; i++)
          d.getInt16(44 + i * 2, Endian.little).abs(),
      ];
      expect(head.reduce(math.max), greaterThan(300), reason: '$name 起音');
      total += bytes.length;
    }
    expect(total, lessThan(500 * 1024));
  });

  test('播放连续失败两次：自动重新载入', () async {
    var playOk = false;
    mock(load: (m) => {'ok': true, 'engine': m}, play: () => playOk);
    final s = ClickSound(channel: channel);
    await s.init();
    calls.clear();
    s.play(ClickLevel.strong, 1, 1);
    await pumpEventQueue();
    expect(loadModes(), isEmpty);
    s.play(ClickLevel.weak, 1, 2);
    await pumpEventQueue();
    expect(loadModes(), ['pool']);
    playOk = true;
    expect(s.status, ClickStatus.ready);
  });
}
