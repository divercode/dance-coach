// BUG-05：段落、节拍和下载好的视频会丢（1.1～1.4、1.9）。
import 'dart:convert';

import 'package:dance_coach/models.dart';
import 'package:dance_coach/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, Object?> seg(String id, {int a = 1000}) => {
  'id': id,
  'name': '段落 $id',
  'aMs': a,
  'bMs': a + 4000,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('UT-02 段落数据里有一条坏的（1.4）', () {
    const key = 'segments:1_2';

    test('3 条里第 2 条坏了：读出 2 条；再存 1 条后 3 条；原始数据有备份', () async {
      final raw = jsonEncode([
        seg('a'),
        {'id': 'b', 'name': '坏的', 'aMs': '不是数字', 'config': 3},
        seg('c', a: 9000),
      ]);
      SharedPreferences.setMockInitialValues({key: raw});
      final list = await Store.loadSegments(key);
      expect(list.map((s) => s.id), ['a', 'c']);
      await Store.saveSegments(key, [
        ...list,
        Segment(
          id: 'd',
          name: '新的',
          a: const Duration(seconds: 20),
          b: const Duration(seconds: 24),
          config: const PracticeConfig(),
        ),
      ]);
      expect((await Store.loadSegments(key)).map((s) => s.id), ['a', 'c', 'd']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(Store.segmentsBackupKey(key)), raw);
    });

    test('整个不是 JSON：读出空列表，原始数据有备份，存新的不会把备份冲掉', () async {
      SharedPreferences.setMockInitialValues({key: '{坏'});
      expect(await Store.loadSegments(key), isEmpty);
      await Store.saveSegments(key, const []);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(Store.segmentsBackupKey(key)), '{坏');
    });

    test('数据正常时不备份', () async {
      SharedPreferences.setMockInitialValues({
        key: jsonEncode([seg('a')]),
      });
      expect((await Store.loadSegments(key)).length, 1);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(Store.segmentsBackupKey(key)), isNull);
    });
  });
}
