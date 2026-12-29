import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'beat/beat_grid.dart';
import 'beat/start_latency.dart';
import 'models.dart';
import 'ui/view_framing.dart';

/// 离开一个视频时的练习状态，下次打开同一个视频时恢复。
class PracticeState {
  const PracticeState({
    this.a,
    this.b,
    this.config = const PracticeConfig(),
    this.loopEnabled = true,
    this.mirrored,
    this.bpm,
    this.beatGrid,
    this.beatGridLegacy = false,
    this.beatDetected,
    this.beatAuto,
    this.beatReviewPrompted = false,
    this.beatDetectErrors = 0,
    this.framing,
  });

  /// FEAT-04：这个视频自动识别过的结果（`high` / `medium` / `silent` / `noBeat` /
  /// `tempoChange` / `error`），有值就不再自动识别。
  final String? beatDetected;

  /// 当前网格是自动识别的、用户没改过：可信度 `high` / `medium`；
  /// `oneUnsure`：可信度高但"1"没把握（OPT-09 K2）。
  final String? beatAuto;

  /// 可信度中的网格已经提示过核对。
  final bool beatReviewPrompted;

  /// 自动识别连续解码出错的次数（OPT-09 K3）：出错不记成"识别过"，连续 3 次才停。
  final int beatDetectErrors;

  final Duration? a;
  final Duration? b;
  final PracticeConfig config;
  final bool loopEnabled;

  /// null 表示用默认（按文件名判断）。
  final bool? mirrored;
  final double? bpm;

  /// 节拍网格（FEAT-01）。
  final BeatGrid? beatGrid;

  /// 网格是从只保存了 BPM 的旧数据推出来的，起拍点不可信，建议重新跟拍。
  final bool beatGridLegacy;

  /// 画面放大到哪里（FEAT-06），null 表示没有放大。
  final Framing? framing;

  Map<String, Object?> toJson() => {
    if (a != null) 'aMs': a!.inMilliseconds,
    if (b != null) 'bMs': b!.inMilliseconds,
    'config': config.toJson(),
    'loop': loopEnabled,
    if (mirrored != null) 'mirrored': mirrored,
    if (bpm != null) 'bpm': bpm,
    if (beatGrid != null) 'beatGrid': beatGrid!.toJson(),
    if (beatGridLegacy) 'beatGridLegacy': true,
    if (beatDetected != null) 'beatDetected': beatDetected,
    if (beatAuto != null) 'beatAuto': beatAuto,
    if (beatReviewPrompted) 'beatReviewPrompted': true,
    if (beatDetectErrors > 0) 'beatDetectErrors': beatDetectErrors,
    if (framing != null) 'framing': framing!.toJson(),
  };

  factory PracticeState.fromJson(Map<String, Object?> j) {
    Duration? ms(String k) =>
        j[k] is num ? Duration(milliseconds: (j[k] as num).toInt()) : null;
    final cfg = j['config'];
    final bpm = (j['bpm'] as num?)?.toDouble();
    var grid = BeatGrid.fromJson(j['beatGrid']);
    var legacy = j['beatGridLegacy'] as bool? ?? false;
    // 旧版本只存了 BPM：起拍点取视频开头，并提示重新跟拍。
    if (grid == null && bpm != null && bpm >= kMinBpm && bpm <= kMaxBpm) {
      grid = BeatGrid(bpm: (bpm * 10).round() / 10);
      legacy = true;
    }
    return PracticeState(
      beatGrid: grid,
      beatGridLegacy: legacy,
      beatDetected: j['beatDetected'] as String?,
      beatAuto: grid == null ? null : j['beatAuto'] as String?,
      beatReviewPrompted: j['beatReviewPrompted'] as bool? ?? false,
      beatDetectErrors: (j['beatDetectErrors'] as num?)?.toInt() ?? 0,
      a: ms('aMs'),
      b: ms('bMs'),
      config: cfg is Map
          ? PracticeConfig.fromJson(cfg.cast<String, Object?>())
          : const PracticeConfig(),
      loopEnabled: j['loop'] as bool? ?? true,
      mirrored: j['mirrored'] as bool?,
      bpm: bpm,
      framing: Framing.fromJson(j['framing']),
    );
  }
}

/// 本地持久化：每个视频保存的段落和上次的练习状态、上次打开的视频、全局默认设置。
class Store {
  static const _lastVideoKey = 'lastVideoPath';
  static const _defaultsKey = 'defaultConfig';

  /// 用"文件字节数 + 时长"识别同一个视频。从相册选出来的文件每次路径可能不同。
  static String videoKey(int lengthBytes, Duration duration) =>
      'segments:${lengthBytes}_${duration.inMilliseconds}';

  static String _stateKey(String videoKey) => 'state:$videoKey';
  static String _pathKey(String path) => 'keyOf:$path';

  /// 段落数据有坏的时，原始数据先存一份在这里，再覆盖也找得回来（BUG-05 1.4）。
  static String segmentsBackupKey(String videoKey) => 'backup:$videoKey';

  /// 读一个视频的段落。坏掉的那一条跳过，其余照常（BUG-05 1.4：原来一条出错就返回空列表，
  /// 用户再存一个就把原来的都覆盖了）。有坏的时把原始数据备份一份（已经有备份就不再覆盖）。
  static Future<List<Segment>> loadSegments(String videoKey) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(videoKey);
    if (raw == null) return [];
    var bad = false;
    final out = <Segment>[];
    try {
      final list = jsonDecode(raw) as List;
      for (final item in list) {
        try {
          if (item is! Map) throw const FormatException('不是对象');
          out.add(Segment.fromJson(item.cast<String, Object?>()));
        } catch (e) {
          bad = true;
          debugPrint('segments $videoKey: 跳过一条坏数据：$e');
        }
      }
    } catch (e) {
      bad = true;
      debugPrint('segments $videoKey: 整个读不出来：$e');
    }
    if (bad) {
      final backup = segmentsBackupKey(videoKey);
      if (prefs.getString(backup) == null) await prefs.setString(backup, raw);
    }
    return out;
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

  static Future<PracticeState?> loadState(String videoKey) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_stateKey(videoKey));
    if (raw == null) return null;
    try {
      return PracticeState.fromJson(
        (jsonDecode(raw) as Map).cast<String, Object?>(),
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveState(String videoKey, PracticeState state) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_stateKey(videoKey), jsonEncode(state.toJson()));
  }

  /// 新视频默认用的练习设置（上次用过的倒计时、休息等）。速度总是从 1× 开始，渐进加速和
  /// 分解练习是针对某一段开的，不带到新视频（BUG-06 2.6）。
  static Future<PracticeConfig> loadDefaults() async {
    // 从来没存过的新用户：每遍都倒数太啰嗦，只在第一遍倒。PracticeConfig 自己的默认值不能改，
    // 旧存档缺这一项时要按"每遍"读。
    const fresh = PracticeConfig(
      countdownTrigger: CountdownTrigger.firstLoopOnly,
    );
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_defaultsKey);
    if (raw == null) return fresh;
    try {
      return PracticeConfig.fromJson(
        (jsonDecode(raw) as Map).cast<String, Object?>(),
      ).copyWith(speed: 1.0, trainerEnabled: false, drillMode: DrillMode.off);
    } catch (_) {
      return fresh;
    }
  }

  static Future<void> saveDefaults(PracticeConfig config) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_defaultsKey, jsonEncode(config.toJson()));
  }

  static const _metronomeKey = 'metronome';

  static Future<MetronomeSettings> loadMetronome() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_metronomeKey);
    if (raw == null) return const MetronomeSettings();
    try {
      return MetronomeSettings.fromJson(
        (jsonDecode(raw) as Map).cast<String, Object?>(),
      );
    } catch (_) {
      return const MetronomeSettings();
    }
  }

  static Future<void> saveMetronome(MetronomeSettings s) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_metronomeKey, jsonEncode(s.toJson()));
  }

  static const _startLatencyKey = 'startLatency';

  /// 起播延迟的实测样本（OPT-05），按设备全局保存，按输出方式和种类分开。
  static Future<StartLatencyModel> loadStartLatency() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_startLatencyKey);
    if (raw == null) return StartLatencyModel();
    try {
      return StartLatencyModel.fromJson(jsonDecode(raw));
    } catch (_) {
      return StartLatencyModel();
    }
  }

  static Future<void> saveStartLatency(StartLatencyModel model) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_startLatencyKey, jsonEncode(model.toJson()));
  }

  static const _recordStartLatencyKey = 'recordStartLatency';

  /// 录制页自己的起播延迟样本（OPT-10 2.1 第 7 条）：每录一条都新开一个播放器、摄像头又在录，
  /// 走起来可能比练习页慢，和练习页的分开记。
  static Future<StartLatencyModel> loadRecordStartLatency() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_recordStartLatencyKey);
    if (raw == null) return StartLatencyModel();
    try {
      return StartLatencyModel.fromJson(jsonDecode(raw));
    } catch (_) {
      return StartLatencyModel();
    }
  }

  static Future<void> saveRecordStartLatency(StartLatencyModel model) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_recordStartLatencyKey, jsonEncode(model.toJson()));
  }

  static const _exportLabelsKey = 'exportLabels';

  static const _recordWalkInKey = 'recordWalkInSec';

  /// 录制页的走位时间（秒，OPT-10 2.3）：0 / 5 / 10 / 20，默认 10。
  static Future<int> loadRecordWalkIn() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getInt(_recordWalkInKey);
    return const [0, 5, 10, 20].contains(v) ? v! : 10;
  }

  static Future<void> saveRecordWalkIn(int seconds) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_recordWalkInKey, seconds);
  }

  /// 录制对比的手动微调（毫秒），按声音输出方式分开记（BUG-04 2.1）。
  static String _compareOffsetKey(String output) => 'compareOffset:$output';

  static Future<int> loadCompareOffset(String output) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_compareOffsetKey(output)) ?? 0;
  }

  static Future<void> saveCompareOffset(String output, int ms) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_compareOffsetKey(output), ms);
  }

  /// 合成视频里是否显示"原视频""我的录像"标签，默认显示。
  static Future<bool> loadExportLabels() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_exportLabelsKey) ?? true;
  }

  static Future<void> saveExportLabels(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_exportLabelsKey, value);
  }

  static const _bigBoardKey = 'bigBoard';

  /// 全屏大字板是否用特大号（FEAT-06），所有视频共用，默认关。
  static Future<bool> loadBigBoard() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_bigBoardKey) ?? false;
  }

  static Future<void> saveBigBoard(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_bigBoardKey, value);
  }

  /// 记下文件路径对应的视频标识，删除文件时用来清理它的数据。
  static Future<void> rememberKey(String path, String videoKey) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_pathKey(path), videoKey);
  }

  /// 删掉某个视频文件的段落、练习状态等数据。
  static Future<void> forgetVideo(String path) async {
    final prefs = await SharedPreferences.getInstance();
    final key = prefs.getString(_pathKey(path));
    await prefs.remove(_pathKey(path));
    if (prefs.getString(_lastVideoKey) == path) {
      await prefs.remove(_lastVideoKey);
    }
    if (key == null) return;
    // 同一个视频可能还有别的副本（路径不同、内容相同），那就保留数据。
    final stillUsed = prefs.getKeys().any(
      (k) => k.startsWith('keyOf:') && prefs.getString(k) == key,
    );
    if (stillUsed) return;
    await prefs.remove(key);
    await prefs.remove(_stateKey(key));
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
