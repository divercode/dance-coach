import 'package:dance_coach/remote/remote_keys.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// FEAT-08：按键对应哪个动作、连按、去重、长按（UT-01～UT-03）。
void main() {
  const native = RemoteKeySource.native;
  const enter = LogicalKeyboardKey.enter;
  const space = LogicalKeyboardKey.space;

  Duration ms(int v) => Duration(milliseconds: v);

  group('UT-01 按键对应的动作', () {
    final table = <LogicalKeyboardKey, RemoteAction>{
      enter: RemoteAction.playPause,
      LogicalKeyboardKey.numpadEnter: RemoteAction.playPause,
      space: RemoteAction.playPause,
      LogicalKeyboardKey.mediaPlayPause: RemoteAction.playPause,
      LogicalKeyboardKey.mediaPlay: RemoteAction.playPause,
      LogicalKeyboardKey.mediaPause: RemoteAction.playPause,
      LogicalKeyboardKey.pageDown: RemoteAction.next,
      LogicalKeyboardKey.arrowRight: RemoteAction.next,
      LogicalKeyboardKey.arrowDown: RemoteAction.next,
      LogicalKeyboardKey.mediaTrackNext: RemoteAction.next,
      LogicalKeyboardKey.pageUp: RemoteAction.previous,
      LogicalKeyboardKey.arrowLeft: RemoteAction.previous,
      LogicalKeyboardKey.arrowUp: RemoteAction.previous,
      LogicalKeyboardKey.mediaTrackPrevious: RemoteAction.previous,
      LogicalKeyboardKey.f5: RemoteAction.restart,
      LogicalKeyboardKey.keyB: RemoteAction.restart,
      LogicalKeyboardKey.period: RemoteAction.restart,
      LogicalKeyboardKey.home: RemoteAction.restart,
      LogicalKeyboardKey.escape: RemoteAction.restart,
    };

    test('需求 2.2 表里的每个键都触发对应的动作，并且吃掉', () {
      for (final MapEntry(key: key, value: action) in table.entries) {
        final press = RemoteKeyLogic().down(key, at: ms(0));
        expect(press.kind, RemotePressKind.action, reason: '$key');
        expect(press.action, action, reason: '$key');
        expect(press.consumed, isTrue, reason: '$key');
      }
    });

    test('音量键、拍照键：安卓端拦下来的才当遥控，Flutter 收到的照常调音量', () {
      for (final code in [24, 25, 27]) {
        final key = remoteKeyFromAndroid(code)!;
        final taken = RemoteKeyLogic().down(key, at: ms(0), source: native);
        expect(taken.action, RemoteAction.playPause, reason: '$code');
        final passed = RemoteKeyLogic().down(key, at: ms(0));
        expect(passed.kind, RemotePressKind.localKey, reason: '$code');
        expect(passed.action, isNull);
        expect(passed.consumed, isFalse);
      }
      expect(remoteKeyFromAndroid(24), LogicalKeyboardKey.audioVolumeUp);
      expect(remoteKeyFromAndroid(25), LogicalKeyboardKey.audioVolumeDown);
      expect(remoteKeyFromAndroid(27), LogicalKeyboardKey.camera);
      expect(remoteKeyFromAndroid(66), isNull);
    });

    test('拍照键按一半（对焦）没有动作，按到底只算一次播放 / 暂停', () {
      final logic = RemoteKeyLogic();
      final focus = logic.down(
        remoteKeyFromAndroid(80)!,
        at: ms(0),
        source: native,
      );
      expect(focus.action, isNull);
      final camera = logic.down(
        remoteKeyFromAndroid(27)!,
        at: ms(100),
        source: native,
      );
      expect(camera.action, RemoteAction.playPause);
    });

    test('不认识的键不处理，也不吃', () {
      for (final key in [
        LogicalKeyboardKey.keyA,
        LogicalKeyboardKey.tab,
        LogicalKeyboardKey.headsetHook,
        LogicalKeyboardKey.audioVolumeMute,
      ]) {
        final press = RemoteKeyLogic().down(key, at: ms(0));
        expect(press.kind, RemotePressKind.none, reason: '$key');
        expect(press.consumed, isFalse, reason: '$key');
      }
    });

    test('返回键永远不处理，试键时也不吃', () {
      const back = LogicalKeyboardKey.goBack;
      final logic = RemoteKeyLogic();
      expect(logic.down(back, at: ms(0), id: back).consumed, isFalse);
      expect(
        logic.down(back, at: ms(1000), id: back, takeAll: true).consumed,
        isFalse,
      );
      expect(logic.up(back), isFalse);
    });

    test('不响应时全部放行，也不算进连按', () {
      final logic = RemoteKeyLogic();
      final off = logic.down(enter, at: ms(0), id: enter, respond: false);
      expect(off.kind, RemotePressKind.none);
      expect(off.consumed, isFalse);
      expect(logic.up(enter), isFalse);
      expect(logic.down(enter, at: ms(200)).action, RemoteAction.playPause);
    });
  });

  group('UT-02 连按', () {
    /// 按两下播放键，返回第二下的动作。
    RemoteAction? second(int gap, {LogicalKeyboardKey key = enter}) {
      final logic = RemoteKeyLogic();
      expect(logic.down(enter, at: ms(5000)).action, RemoteAction.playPause);
      return logic.down(key, at: ms(5000 + gap)).action;
    }

    test('间隔 100、449、450ms 是从头再来，451ms 是又一次播放 / 暂停', () {
      expect(second(100), RemoteAction.restart);
      expect(second(449), RemoteAction.restart);
      expect(second(450), RemoteAction.restart);
      expect(second(451), RemoteAction.playPause);
    });

    test('第一下立即生效，不等第二下', () {
      final press = RemoteKeyLogic().down(enter, at: Duration.zero);
      expect(press.action, RemoteAction.playPause);
    });

    test('两个不同的播放键也算连按', () {
      expect(second(200, key: space), RemoteAction.restart);
    });

    test('音量加、音量减各按一下也算连按', () {
      final logic = RemoteKeyLogic();
      logic.down(remoteKeyFromAndroid(24)!, at: ms(0), source: native);
      final press = logic.down(
        remoteKeyFromAndroid(25)!,
        at: ms(200),
        source: native,
      );
      expect(press.action, RemoteAction.restart);
    });

    test('三连按：播放 / 暂停、从头再来，后面多按的不算但要吃掉', () {
      final logic = RemoteKeyLogic();
      expect(logic.down(enter, at: ms(0)).action, RemoteAction.playPause);
      expect(logic.down(enter, at: ms(200)).action, RemoteAction.restart);
      for (final at in [400, 600, 1050]) {
        final more = logic.down(enter, at: ms(at));
        expect(more.kind, RemotePressKind.extraTap, reason: '$at');
        expect(more.action, isNull);
        expect(more.consumed, isTrue);
      }
      // 停下来超过 450ms 再按，重新从第一下数起。
      expect(logic.down(enter, at: ms(1501)).action, RemoteAction.playPause);
      expect(logic.down(enter, at: ms(1700)).action, RemoteAction.restart);
    });

    test('播放键后面接翻页键：各做各的；再按播放键重新数', () {
      final logic = RemoteKeyLogic();
      expect(logic.down(enter, at: ms(0)).action, RemoteAction.playPause);
      expect(
        logic.down(LogicalKeyboardKey.pageDown, at: ms(150)).action,
        RemoteAction.next,
      );
      expect(logic.down(enter, at: ms(300)).action, RemoteAction.playPause);
    });

    test('翻页键连按每下都算，不会变成从头再来', () {
      final logic = RemoteKeyLogic();
      for (final at in [0, 100, 200, 300]) {
        expect(
          logic.down(LogicalKeyboardKey.pageDown, at: ms(at)).action,
          RemoteAction.next,
        );
      }
    });

    test('翻页笔的放映键轮流发 F5 和 Esc，每一下都是从头再来', () {
      final logic = RemoteKeyLogic();
      for (final (i, key) in [
        LogicalKeyboardKey.f5,
        LogicalKeyboardKey.escape,
        LogicalKeyboardKey.f5,
      ].indexed) {
        expect(
          logic.down(key, at: ms(i * 1000)).action,
          RemoteAction.restart,
          reason: '$i',
        );
      }
    });

    test('进出“按一下试试”后重新数', () {
      final logic = RemoteKeyLogic();
      logic.down(enter, at: ms(0));
      logic.resetTaps();
      expect(logic.down(enter, at: ms(100)).action, RemoteAction.playPause);
    });
  });

  group('同一次按键不触发两次', () {
    test('同一个键从安卓端和 Flutter 两条路各来一次，只算一次', () {
      final logic = RemoteKeyLogic();
      // 自拍器按一下同时发音量加和回车，兼顾苹果和安卓。
      final volume = logic.down(
        remoteKeyFromAndroid(24)!,
        at: ms(0),
        source: native,
      );
      expect(volume.action, RemoteAction.playPause);
      final same = logic.down(enter, at: ms(20));
      expect(same.kind, RemotePressKind.duplicate);
      expect(same.action, isNull);
      expect(same.consumed, isTrue);
      // 重复的那一下不算进连按：真的再按一下才是从头再来。
      expect(
        logic
            .down(remoteKeyFromAndroid(24)!, at: ms(300), source: native)
            .action,
        RemoteAction.restart,
      );
      expect(
        logic.down(enter, at: ms(315)).kind,
        isNot(RemotePressKind.action),
      );
    });

    test('80ms 以外的不同键是两下', () {
      final logic = RemoteKeyLogic();
      logic.down(enter, at: ms(0));
      expect(logic.down(space, at: ms(60)).kind, RemotePressKind.duplicate);
      expect(logic.down(space, at: ms(80)).kind, RemotePressKind.duplicate);
      expect(logic.down(space, at: ms(130)).action, RemoteAction.restart);
      final next = RemoteKeyLogic()..down(enter, at: ms(0));
      expect(next.down(space, at: ms(81)).action, RemoteAction.restart);
    });

    test('先按下的后送到，也认得出是同一次', () {
      final logic = RemoteKeyLogic();
      logic.down(enter, at: ms(1005));
      final late = logic.down(
        remoteKeyFromAndroid(24)!,
        at: ms(1000),
        source: native,
      );
      expect(late.kind, RemotePressKind.duplicate);
    });

    test('同一个键又来一次按下，隔多近都是又按了一下', () {
      final logic = RemoteKeyLogic();
      logic.down(enter, at: ms(0));
      expect(logic.down(enter, at: ms(10)).action, RemoteAction.restart);
    });
  });

  group('UT-03 长按和抬起', () {
    test('长按的重复不触发动作，和抬起一起吃掉', () {
      final logic = RemoteKeyLogic();
      logic.down(enter, at: ms(0), id: 'k');
      expect(logic.repeat('k'), isTrue);
      expect(logic.repeat('k'), isTrue);
      expect(logic.up('k'), isTrue);
      // 重复没有算进连按。
      expect(
        logic.down(enter, at: ms(451), id: 'k').action,
        RemoteAction.playPause,
      );
    });

    test('只有抬起、只有重复，没有按下：放行', () {
      final logic = RemoteKeyLogic();
      expect(logic.up('k'), isFalse);
      expect(logic.repeat('k'), isFalse);
    });

    test('放行的按下，抬起也放行', () {
      final logic = RemoteKeyLogic();
      logic.down(LogicalKeyboardKey.keyA, at: ms(0), id: 'a');
      expect(logic.repeat('a'), isFalse);
      expect(logic.up('a'), isFalse);
    });

    test('按着时开始不响应（例如弹出了对话框），抬起仍然吃掉', () {
      final logic = RemoteKeyLogic();
      logic.down(enter, at: ms(0), id: 'k');
      logic.resetTaps();
      expect(logic.up('k'), isTrue);
    });

    test('丢了抬起，下一次放行的按下不会留着旧记录', () {
      final logic = RemoteKeyLogic();
      logic.down(enter, at: ms(0), id: 'k');
      logic.down(enter, at: ms(2000), id: 'k', respond: false);
      expect(logic.up('k'), isFalse);
    });
  });

  test('键名说人话，不认识的给出能反馈的名字', () {
    expect(remoteKeyName(LogicalKeyboardKey.audioVolumeUp), '音量加');
    expect(remoteKeyName(LogicalKeyboardKey.pageDown), '翻页（Page Down）');
    expect(remoteKeyName(LogicalKeyboardKey.period), '句点（.）');
    expect(remoteKeyName(LogicalKeyboardKey.f5), 'F5');
    expect(remoteKeyName(LogicalKeyboardKey.keyB), 'B');
    expect(
      remoteKeyName(
        const LogicalKeyboardKey(LogicalKeyboardKey.androidPlane | 188),
      ),
      '键码 188',
    );
    expect(remoteKeyName(const LogicalKeyboardKey(0x99900000123)), isNotEmpty);
  });
}
