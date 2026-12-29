// 识别完了但正在练：结果先挂起，这一遍结束或停下后再用（FEAT-04 修订 V4）。
// 只有纯逻辑，不依赖界面，方便测试（OPT-06 U2）。
import 'beat_grid.dart';

/// 挂起的识别结果。
class PendingDetect {
  const PendingDetect({
    required this.videoKey,
    required this.outcome,
    required this.grid,
    required this.oneUnsure,
    required this.manual,
    required this.loop,
  });

  /// 是哪个视频的结果（`Store.videoKey`）。应用前要和当前视频核对（U2）。
  final String videoKey;

  /// 见 `detectOutcome`。
  final String outcome;
  final BeatGrid grid;

  /// "1"猜得没把握（OPT-09 K2）。
  final bool oneUnsure;

  /// 用户点了"自动识别"（已确认覆盖）。
  final bool manual;

  /// 挂起时正在练第几遍，换到下一遍就可以用了。
  final int loop;
}

/// 放挂起结果的地方，最多一个。
class PendingDetectSlot {
  PendingDetect? _held;

  bool get isEmpty => _held == null;

  void hold(PendingDetect p) => _held = p;

  /// 换视频、重新识别时清掉。
  void clear() => _held = null;

  /// 引擎状态变了时调用，取出现在可以应用的结果；不能用时返回 null：
  /// - 结果不是当前视频 [videoKey] 的：丢掉（U2，不能存成别的视频的网格）；
  /// - 还在练挂起时的那一遍（[practicing] 且第 [loop] 遍没变）：继续挂着。播放中重新设了点、
  ///   遍数记成 0 的（OPT-11 2.1 第 5 条）也还在这一遍，等回到起点算第 1 遍时再用。
  PendingDetect? take({
    required String? videoKey,
    required bool practicing,
    required int loop,
  }) {
    final p = _held;
    if (p == null) return null;
    if (p.videoKey != videoKey) {
      _held = null;
      return null;
    }
    if (practicing && (loop == p.loop || loop == 0)) return null;
    _held = null;
    return p;
  }
}
