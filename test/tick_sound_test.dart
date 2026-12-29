import 'dart:io';

import 'package:dance_coach/tick_sound.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// 假的音频插件：收下命令，换声音时回一句“准备好了”，和手机上一样。
class _FakeAudio {
  _FakeAudio(this._messenger, String tempDir) {
    _messenger.setMockMethodCallHandler(_global, (call) async => null);
    _messenger.setMockStreamHandler(
      _globalEvents,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    _messenger.setMockMethodCallHandler(_player, _onCall);
    _messenger.setMockMethodCallHandler(_paths, (call) async => tempDir);
  }

  static const _player = MethodChannel('xyz.luan/audioplayers');
  static const _global = MethodChannel('xyz.luan/audioplayers.global');
  static const _globalEvents = EventChannel(
    'xyz.luan/audioplayers.global/events',
  );
  static const _paths = MethodChannel('plugins.flutter.io/path_provider');

  final TestDefaultBinaryMessenger _messenger;
  final _sinks = <String, MockStreamHandlerEventSink>{};
  final calls = <String>[];

  /// 和手机上的插件一样（BUG-10）：每个播放器记着在不在放。低延迟方式从来不报放完，
  /// 正在放时再 resume 不出声；stop / pause / release 才清掉。
  final _playing = <String, bool>{};
  final _url = <String, String>{};

  /// 真的出了声的，按先后：'高'、'低' 或 '提示'（看装的是哪个声音文件）。
  final sounded = <String>[];

  /// 装声音要这么久才回"准备好了"；装不上（报错）；一直不回。
  Duration prepareDelay = Duration.zero;
  bool prepareFails = false;
  bool prepareNever = false;

  int count(String method) => calls.where((c) => c == method).length;

  Future<Object?> _onCall(MethodCall call) async {
    calls.add(call.method);
    final args = call.arguments as Map;
    final id = args['playerId'] as String;
    switch (call.method) {
      case 'resume':
        if (_playing[id] != true) {
          _playing[id] = true;
          final url = _url[id] ?? '';
          sounded.add(
            url.contains('high')
                ? '高'
                : url.contains('cue')
                ? '提示'
                : '低',
          );
        }
      case 'stop' || 'pause' || 'release':
        _playing[id] = false;
      case 'create':
        _messenger.setMockStreamHandler(
          EventChannel('xyz.luan/audioplayers/events/$id'),
          MockStreamHandler.inline(
            onListen: (_, sink) {
              _sinks[id] = sink;
            },
          ),
        );
      case 'setSourceUrl':
        _url[id] = args['url'] as String;
        if (prepareFails) {
          throw PlatformException(code: 'source', message: '装不上');
        }
        if (prepareNever) return null;
        if (prepareDelay > Duration.zero) {
          Future<void>.delayed(prepareDelay).then(
            (_) => _sinks[id]!.success({
              'event': 'audio.onPrepared',
              'value': true,
            }),
          );
          return null;
        }
        _sinks[id]!.success({'event': 'audio.onPrepared', 'value': true});
      case 'getCurrentPosition':
        return 0;
    }
    return null;
  }

  void dispose() {
    _messenger.setMockMethodCallHandler(_global, null);
    _messenger.setMockStreamHandler(_globalEvents, null);
    _messenger.setMockMethodCallHandler(_player, null);
    _messenger.setMockMethodCallHandler(_paths, null);
    for (final id in _sinks.keys) {
      _messenger.setMockStreamHandler(
        EventChannel('xyz.luan/audioplayers/events/$id'),
        null,
      );
    }
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  // BUG-06 2.12：播放器自带的“每帧问一次播到哪了”没人停它，每响一声就多挂一条，
  // 响过几十声以后主线程一直是满的，停下来也不降。
  test('20 次倒计时的滴答声响完，没有留下每帧都跑的东西', () async {
    final dir = Directory.systemTemp.createTempSync('tick_sound_test');
    final audio = _FakeAudio(binding.defaultBinaryMessenger, dir.path);
    addTearDown(() {
      audio.dispose();
      dir.deleteSync(recursive: true);
    });

    final sound = TickSound();
    await sound.init();
    final before = binding.transientCallbackCount;

    for (var countdown = 0; countdown < 20; countdown++) {
      for (var left = 5; left > 0; left--) {
        sound.tick(last: left == 1);
        await pumpEventQueue();
      }
    }
    // 声音照常响：每一下都真的发给了手机。
    expect(audio.count('resume'), 100);

    expect(binding.transientCallbackCount, before);
    expect(audio.count('getCurrentPosition'), 0, reason: '不问播到哪了');

    await sound.dispose();
  });

  // BUG-10：低延迟方式不报放完，插件一直当它在放，不先 stop 的话之后的播放命令全被丢掉，
  // 两个播放器各自一辈子只响一次。按"真的出声"数。
  test('20 次倒计时，每次 5 声都真的响了，最后一声是高音', () async {
    final dir = Directory.systemTemp.createTempSync('tick_sound_test');
    final audio = _FakeAudio(binding.defaultBinaryMessenger, dir.path);
    addTearDown(() {
      audio.dispose();
      dir.deleteSync(recursive: true);
    });

    final sound = TickSound();
    await sound.init();
    for (var countdown = 0; countdown < 20; countdown++) {
      for (var left = 5; left > 0; left--) {
        sound.tick(last: left == 1);
        await pumpEventQueue();
      }
    }
    expect(audio.sounded, hasLength(100));
    for (var countdown = 0; countdown < 20; countdown++) {
      expect(audio.sounded.sublist(countdown * 5, countdown * 5 + 5), [
        '低',
        '低',
        '低',
        '低',
        '高',
      ], reason: '第 ${countdown + 1} 次倒计时');
    }
    await sound.dispose();
  });
  _FakeAudio fake(TestWidgetsFlutterBinding binding) {
    final dir = Directory.systemTemp.createTempSync('tick_sound_test');
    final audio = _FakeAudio(binding.defaultBinaryMessenger, dir.path);
    addTearDown(() {
      audio.dispose();
      dir.deleteSync(recursive: true);
    });
    return audio;
  }

  test('UT-02 声音装好要 80ms：init 返回时已经装好，第一声叫了就响', () async {
    final audio = fake(binding)
      ..prepareDelay = const Duration(milliseconds: 80);
    final sound = TickSound();
    await sound.init();
    sound.tick(last: false);
    await pumpEventQueue();
    expect(audio.sounded, ['低']);
    await sound.dispose();
  });

  test('UT-03 连着叫两下不等前一下做完：不报错，都响；隔 0.3 秒再叫照样响', () async {
    final audio = fake(binding);
    final sound = TickSound();
    await sound.init();
    sound.tick(last: false);
    sound.tick(last: false);
    await pumpEventQueue();
    expect(audio.sounded, ['低', '低']);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    sound.tick(last: true);
    await pumpEventQueue();
    expect(audio.sounded, ['低', '低', '高']);
    await sound.dispose();
  });

  test('UT-04 刚叫了一声就释放（倒计时里退出录制页）：没有漏接的错误', () async {
    fake(binding);
    final sound = TickSound();
    await sound.init();
    sound.tick(last: false);
    await sound.dispose();
    await pumpEventQueue();
  });

  test('UT-06 声音装不上、一直不回"准备好了"：不报错，叫了也不出错', () async {
    final failing = fake(binding)..prepareFails = true;
    final a = TickSound();
    await a.init();
    a.tick(last: true);
    await pumpEventQueue();
    expect(failing.sounded, isEmpty);
    await a.dispose();
  });

  test('UT-06 一直不回"准备好了"：init 最多等 3 秒就返回，叫了不出错', () async {
    final never = fake(binding)..prepareNever = true;
    final b = TickSound();
    final started = DateTime.now();
    await b.init();
    expect(
      DateTime.now().difference(started),
      lessThan(const Duration(seconds: 5)),
    );
    b.tick(last: false);
    await pumpEventQueue();
    expect(never.sounded, isEmpty);
    await b.dispose();
  });

  // OPT-10 2.3：录制页走位最后 3 秒的提示音，用自己的一个播放器、自己的声音文件，每一声都响，
  // 和倒计时的两种"滴"不一样，也不挡它们。
  test('走位提示音：每一声都响，和滴答声分开，用的是另一个声音文件', () async {
    final dir = Directory.systemTemp.createTempSync('tick_sound_test');
    final audio = _FakeAudio(binding.defaultBinaryMessenger, dir.path);
    addTearDown(() {
      audio.dispose();
      dir.deleteSync(recursive: true);
    });
    final sound = TickSound();
    await sound.init();
    for (var i = 0; i < 3; i++) {
      sound.cue();
      await pumpEventQueue();
    }
    sound.tick(last: false);
    await pumpEventQueue();
    sound.tick(last: true);
    await pumpEventQueue();
    for (var i = 0; i < 3; i++) {
      sound.cue();
      await pumpEventQueue();
    }
    expect(audio.sounded, ['提示', '提示', '提示', '低', '高', '提示', '提示', '提示']);
    final cue = File('${dir.path}/tick_cue.wav');
    final low = File('${dir.path}/tick_low.wav');
    expect(cue.existsSync(), isTrue);
    expect(cue.readAsBytesSync(), isNot(low.readAsBytesSync()));
    await sound.dispose();
  });
}
