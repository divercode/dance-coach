import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// 本地持久化：每个视频保存的段落，以及上次打开的视频路径。
class Store {
  static const _lastVideoKey = 'lastVideoPath';

  /// 用"文件字节数 + 时长"识别同一个视频。从相册选出来的文件每次路径可能不同。
  static String videoKey(int lengthBytes, Duration duration) =>
      'segments:${lengthBytes}_${duration.inMilliseconds}';

  static Future<List<Segment>> loadSegments(String videoKey) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(videoKey);
    if (raw == null) return [];
    try {
      final list = jsonDecode(raw) as List;
      return [
        for (final item in list)
          if (item is Map) Segment.fromJson(item.cast<String, Object?>()),
      ];
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveSegments(
    String videoKey,
    List<Segment> segments,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      videoKey,
      jsonEncode([for (final s in segments) s.toJson()]),
    );
  }

  static Future<String?> lastVideoPath() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_lastVideoKey);
  }

  static Future<void> setLastVideoPath(String path) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_lastVideoKey, path);
  }
}
