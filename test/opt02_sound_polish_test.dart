import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// OPT-02 节拍器发声打磨：报数按听感起点对拍、响度一致、兼容方式不空跑、提前量按方式记住。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ------------------------------------------------------------ 素材（按需求第 2 节同样的方法量）

  Float64List samples(String name) {
    final b = File('assets/voice/$name.wav').readAsBytesSync();
    final d = ByteData.sublistView(b);
    return Float64List.fromList([
      for (var i = 0; i < (b.length - 44) ~/ 2; i++)
        d.getInt16(44 + i * 2, Endian.little) / 32768,
    ]);
  }

  double rmsDb(Float64List c) {
    var s = 0.0;
    for (final v in c) {
      s += v * v;
    }
    return 20 * math.log(math.sqrt(s / c.length)) / math.ln10;
  }

  /// 每 5ms 一段算 RMS，第一次达到最响那段 50% 的时刻。
  int onsetMs(Float64List c) {
    const rate = 22050;
    const w = rate * 5 ~/ 1000;
    final levels = <double>[];
    for (var s = 0; s + w <= c.length; s += w) {
      var e = 0.0;
      for (var i = s; i < s + w; i++) {
        e += c[i] * c[i];
      }
      levels.add(math.sqrt(e / w));
    }
    final top = levels.reduce(math.max);
    return levels.indexWhere((l) => l >= top * 0.5) * 5;
  }

  Map<String, int> onsetsJson() {
    final j =
        jsonDecode(File('assets/voice/onsets.json').readAsStringSync()) as Map;
    return (j['onsetMs'] as Map).cast<String, int>();
  }

  test('AC-2：普通版 8 个字响度相差不超过 1dB，重音版比普通版响 3～4dB', () {
    final normal = {for (var n = 1; n <= 8; n++) n: rmsDb(samples('n$n'))};
    final spread =
        normal.values.reduce(math.max) - normal.values.reduce(math.min);
    expect(spread, lessThanOrEqualTo(1.0), reason: '$normal');
    final a1 = rmsDb(samples('a1')) - normal[1]!;
    final a5 = rmsDb(samples('a5')) - normal[5]!;
    expect(a1, inInclusiveRange(3.0, 4.0));
    expect(a5, inInclusiveRange(3.0, 4.0));
  });

  test('AC-1：onsets.json 和素材实测的听感起点一致（换素材要重新生成）', () {
    final json = onsetsJson();
    expect(json.keys.toSet(), ClickSound.voiceAssets.toSet());
    for (final name in ClickSound.voiceAssets) {
      expect(json[name], closeTo(onsetMs(samples(name)), 5), reason: name);
    }
    // 素材的听感起点本身差得很多，所以必须逐字补偿。
    expect(json['n7']! - json['n2']!, greaterThan(30));
  });

  // ------------------------------------------------------------ 发声时刻

  test('UT-01 / AC-1：发声时刻 = 拍子 − 声音提前量 − 这个字的听感起点，听感起点落在拍上 ±15ms', () {
    final onsets = onsetsJson();
    fakeAsync((async) {
      // 听感起点按 [ClickSound.leadFor] 的规则取：1 拍重音版 a1，5 拍重音版 a5，其他普通版。
      Duration lead(int n, ClickLevel level) {
        final name = n == 1 && level == ClickLevel.strong
            ? 'a1'
            : n == 5 && level == ClickLevel.medium
            ? 'a5'
            : 'n$n';
        return Duration(milliseconds: onsets[name]!);
      }

      late Duration now;
      final fired = <(Duration, int, ClickLevel)>[];
      final driver = MetronomeDriver(
        (level, _, n) => fired.add((now, n, level)),
        soundLead: lead,
      );
      const grid = BeatGrid(bpm: 120, downbeat: Duration(seconds: 1));
      const settings = MetronomeSettings(enabled: true, soundLeadMs: 30);
      // 以 1ms 为步长推进，"now" 精确记录定时器触发的时刻。
      for (var t = 0; t < 6000; t++) {
        now = Duration(milliseconds: t);
        if (t % 16 == 0) {
          driver.onFrame(
            grid: grid,
            settings: settings,
            position: now,
            speed: 1.0,
            playing: true,
            wall: now,
          );
        }
        async.elapse(const Duration(milliseconds: 1));
      }
      expect(fired.length, greaterThanOrEqualTo(9));
      // OPT-03 3.2：视频正好从"七"（0 秒）开始、又没有提前安排时，这一拍也要念（立刻念，会晚），
      // 不再跳过；不晚由界面的 preRoll 保证（见 opt03_first_beat_test.dart）。这里只看之后的拍子。
      expect(fired.first.$2, 7);
      for (final (at, n, level) in fired.skip(1)) {
        // 听感起点到达的时刻 = 发声时刻 + 这个字的起点 + 声音提前量，应该正好在拍上。
        final heard = at + lead(n, level) + const Duration(milliseconds: 30);
        final beatIdx = grid.beatIndexAt(heard).round();
        final off = (heard - grid.beatTime(beatIdx)).inMilliseconds;
        expect(off.abs(), lessThanOrEqualTo(15), reason: '第 $n 拍偏了 ${off}ms');
      }
    });
  });

  test('嗒嗒声不受听感起点影响', () async {
    final s = ClickSound(
      channel: const MethodChannel('dance_coach/test_opt02_a'),
      voiceLoader: () async => throw Exception('不用'),
    );
    expect(s.leadFor(3, ClickLevel.weak), Duration.zero);
    s.setSound(MetronomeSound.click);
    expect(s.leadFor(1, ClickLevel.strong), Duration.zero);
  });

  // ------------------------------------------------------------ 提前量按发声方式记住

  test('UT-02：声音提前量按发声方式分别存取，旧数据只有一个值时两种方式都用它', () {
    final old = MetronomeSettings.fromJson({'soundLeadMs': 40});
    expect(old.leadMsFor('pool'), 40);
    expect(old.leadMsFor('track'), 40);

    // 兼容方式调到 −20，标准方式不变。
    final a = old.withLeadFor('track', -20);
    expect(a.leadMsFor('pool'), 40);
    expect(a.leadMsFor('track'), -20);
    // 标准方式再调，兼容方式不跟着变。
    final b = a.withLeadFor('pool', 60);
    expect(b.leadMsFor('pool'), 60);
    expect(b.leadMsFor('track'), -20);
    // 只调过标准方式：兼容方式保留原来的值，不跟着跑。
    final c = old.withLeadFor('pool', 80);
    expect(c.leadMsFor('track'), 40);
    // 存取。
    final back = MetronomeSettings.fromJson(b.toJson());
    expect(back.leadMsFor('pool'), 60);
    expect(back.leadMsFor('track'), -20);
    expect(
      MetronomeSettings.fromJson({'soundLeadCompatMs': 999}).leadMsFor('track'),
      200,
    );
  });

  // ------------------------------------------------------------ 兼容方式不空跑、自动换方式提示

  group('发声通道', () {
    const channel = MethodChannel('dance_coach/test_opt02');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;

    void mock(Map<String, Object?> Function(String mode) load) {
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'clickLoad') {
          return load((call.arguments as Map)['mode'] as String);
        }
        if (call.method == 'clickPlay') return true;
        return null;
      });
    }

    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    List<bool> actives() => [
      for (final c in calls)
        if (c.method == 'clickActive') (c.arguments as Map)['active'] as bool,
    ];

    test('UT-03：载入后先停着；要响时恢复，不响时暂停，没变化不重复发', () async {
      mock((m) => {'ok': true, 'engine': m});
      final s = ClickSound(channel: channel);
      await s.init(compat: true);
      expect(actives(), [false]);
      s.setActive(true);
      s.setActive(true);
      s.setActive(false);
      await pumpEventQueue();
      expect(actives(), [false, true, false]);
    });

    test('UT-03：重新载入后按当前状态恢复', () async {
      mock((m) => {'ok': true, 'engine': m});
      final s = ClickSound(channel: channel);
      await s.init();
      s.setActive(true);
      calls.clear();
      await s.setCompat(true);
      expect(actives(), [true]);
    });

    test('试听后（不在播放时）让兼容方式停下', () async {
      mock((m) => {'ok': true, 'engine': m});
      final s = ClickSound(channel: channel);
      await s.init(compat: true);
      calls.clear();
      await s.preview(1, gap: Duration.zero);
      expect(actives(), [false]);
    });

    test('AC-4：自动换了发声方式时提示，手动选的不提示', () async {
      mock(
        (m) => m == 'pool'
            ? {'ok': false, 'engine': m, 'detail': 'x'}
            : {'ok': true, 'engine': m},
      );
      final s = ClickSound(channel: channel);
      await s.init();
      expect(s.engine, 'track');
      expect(s.switchedEngine, isTrue);

      mock((m) => {'ok': true, 'engine': m});
      final t = ClickSound(channel: channel);
      await t.init(compat: true);
      expect(t.engine, 'track');
      expect(t.switchedEngine, isFalse);
    });

    test('载入真实素材后，每个字的提前量就是 onsets.json 里的值', () async {
      mock((m) => {'ok': true, 'engine': m});
      final s = ClickSound(channel: channel);
      await s.init();
      final onsets = onsetsJson();
      expect(
        s.leadFor(2, ClickLevel.weak),
        Duration(milliseconds: onsets['n2']!),
      );
      expect(
        s.leadFor(7, ClickLevel.weak),
        Duration(milliseconds: onsets['n7']!),
      );
      expect(
        s.leadFor(1, ClickLevel.strong),
        Duration(milliseconds: onsets['a1']!),
      );
      expect(
        s.leadFor(5, ClickLevel.medium),
        Duration(milliseconds: onsets['a5']!),
      );
      expect(
        s.leadFor(5, ClickLevel.weak),
        Duration(milliseconds: onsets['n5']!),
      );
    });
  });
}
