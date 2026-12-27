// 安卓配置文件里几个写错了 App 照样能跑、别的用例也发现不了的地方（FEAT-08 2.5、2.7）。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _main = 'android/app/src/main';

String _read(String path) =>
    File('$_main/$path')
        .readAsStringSync()
        .replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');

typedef _Style = ({String parent, Map<String, String> items});

/// 一个 styles.xml 里的主题：名字 → 父主题和条目。
Map<String, _Style> _styles(String dir) => {
  for (final style in RegExp(
    r'<style name="(\w+)" parent="([^"]+)">(.*?)</style>',
    dotAll: true,
  ).allMatches(_read('res/$dir/styles.xml')))
    style[1]!: (
      parent: style[2]!,
      items: {
        for (final item in RegExp(
          r'<item name="([^"]+)">([^<]*)</item>',
        ).allMatches(style[3]!))
          item[1]!: item[2]!.trim(),
      },
    ),
};

void main() {
  test('连上、断开外接设备时 Activity 不重建：configChanges 里该有的都有（2.7）', () {
    final activity = RegExp(
      r'<activity\s[^>]*android:name="\.MainActivity"[^>]*>',
    ).firstMatch(_read('AndroidManifest.xml'))![0]!;
    final changes = RegExp(r'android:configChanges="([^"]*)"')
        .firstMatch(activity)![1]!
        .split('|');
    // 少了哪一个，那一项变化时播放页就重开，练到哪、全屏都丢了：
    // 键盘和翻页笔变前三个，转屏变后两个。
    expect(
      changes,
      containsAll([
        'keyboard',
        'keyboardHidden',
        'navigation',
        'orientation',
        'screenSize',
      ]),
    );
  });

  group('外接键盘打开 App 时屏幕四周没有系统的焦点框（2.5）', () {
    const highlight = 'android:defaultFocusHighlightEnabled';

    for (final (dir, base) in [
      ('values-v26', 'values'),
      ('values-night-v26', 'values-night'),
    ]) {
      test('$dir：两个主题都关掉焦点框，其余和 $base 一样', () {
        final styles = _styles(dir);
        final old = _styles(base);
        expect(old.keys, unorderedEquals(['LaunchTheme', 'NormalTheme']));
        expect(styles.keys, unorderedEquals(old.keys));
        for (final MapEntry(key: name, value: style) in styles.entries) {
          expect(style.items[highlight], 'false', reason: name);
          expect(style.parent, old[name]!.parent, reason: name);
          expect({...style.items}..remove(highlight), old[name]!.items);
          // 安卓 7 没有这一项，不写在给它用的那份里。
          expect(old[name]!.items, isNot(contains(highlight)));
        }
      });
    }
  });
}
