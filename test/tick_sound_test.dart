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

  int count(String method) => calls.where((c) => c == method).length;

  Future<Object?> _onCall(MethodCall call) async {
    calls.add(call.method);
    final id = (call.arguments as Map)['playerId'] as String;
    switch (call.method) {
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
}
