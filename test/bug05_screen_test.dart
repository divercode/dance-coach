// BUG-05 播放页：换视频时存段落（1.2）、选相册前就显示"正在导入"（1.2）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dance_coach/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/player_harness.dart';

/// 假相册：选好后要等 [done] 完成才返回（模拟插件把大文件复制进缓存的那几秒）。
class SlowPicker extends ImagePickerPlatform {
  Completer<XFile?> done = Completer();
  int calls = 0;

  @override
  Future<XFile?> getVideo({
    required ImageSource source,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    Duration? maxDuration,
  }) {
    calls++;
    return done.future;
  }
}

Map<String, Object?> seg(String id, int a) => {
  'id': id,
  'name': '段落 $id',
  'aMs': a,
  'bMs': a + 4000,
};

void main() {
  late SlowPicker picker;
  late ImagePickerPlatform oldPicker;
  setUp(() {
    oldPicker = ImagePickerPlatform.instance;
    picker = SlowPicker();
    ImagePickerPlatform.instance = picker;
  });
  tearDown(() => ImagePickerPlatform.instance = oldPicker);

  /// 相册里的新视频（32 字节，和旧视频的 16 字节不一样，所以是另一个视频）。
  XFile newVideo() {
    final dir = Directory.systemTemp.createTempSync('picked_');
    final f = File('${dir.path}/新视频.mp4')..writeAsBytesSync(List.filled(32, 1));
    return XFile(f.path, name: '新视频.mp4');
  }

  testWidgets('UT-01 弹着"保存段落"时换了视频再点保存：旧视频 4 个，新视频 0 个', (tester) async {
    final p = await pumpPlayer(
      tester,
      state: PracticeState(
        beatDetected: 'silent',
        a: const Duration(seconds: 10),
        b: const Duration(seconds: 14),
      ),
      prefs: {},
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      p.videoKey,
      jsonEncode([seg('1', 1000), seg('2', 5000), seg('3', 9000)]),
    );
    // 先点"换一个视频"（插件还在复制），再点"保存当前段落"。
    await p.tapTooltip('换一个视频');
    await p.tapTooltip('保存当前段落');
    expect(find.text('保存段落'), findsOneWidget);
    // 新视频打开了。
    picker.done.complete(newVideo());
    await p.settleUntil(() => p.player.duration > Duration.zero, '新视频没有打开');
    await p.settle();
    await tester.tap(find.text('保存'));
    await p.settle();
    final old = await Store.loadSegments(p.videoKey);
    expect(old.length, 4, reason: old.map((s) => s.name).toString());
    expect(old.last.a, const Duration(seconds: 10));
    final newKey = Store.videoKey(32, const Duration(seconds: 60));
    expect(await Store.loadSegments(newKey), isEmpty);
    await p.advance(const Duration(seconds: 2));
  });

  testWidgets('UT-03 选相册后插件 3 秒才返回：马上看到"正在导入"，"换一个视频"不能再点；取消后恢复', (
    tester,
  ) async {
    final p = await pumpPlayer(tester);
    await p.tapTooltip('换一个视频');
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('正在导入…'), findsOneWidget);
    await p.tapTooltip('换一个视频');
    expect(picker.calls, 1, reason: '导入中又打开了一次相册');
    await tester.pump(const Duration(seconds: 3));
    picker.done.complete(null); // 用户取消
    await p.settle();
    expect(find.text('正在导入…'), findsNothing);
    picker.done = Completer();
    await p.tapTooltip('换一个视频');
    expect(picker.calls, 2);
    picker.done.complete(null);
    await p.settle();
  });
}
