import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../practice_engine.dart';
import '../skin/skin.dart';
import '../test_log.dart';
import 'beat_detect.dart';
import 'beat_grid.dart';
import 'calibrate.dart';
import 'calibrate_video.dart';
import 'metronome.dart';
import 'mic_calibrate.dart';
import 'start_latency.dart';

/// 画面上的当前拍："第 3 个八拍 · 5"，"1"高亮。
class BeatBadge extends StatelessWidget {
  const BeatBadge({
    super.key,
    required this.grid,
    required this.position,
    this.compact = false,
    this.countdown,
  });

  final BeatGrid grid;
  final ValueListenable<Duration> position;

  /// 全屏控件隐藏时：缩小、半透明。
  final bool compact;

  /// 按拍倒计时时念到的数（FEAT-03 2.4），显示它而不是视频位置上的拍号。
  final int? countdown;

  @override
  Widget build(BuildContext context) {
    final skin = SkinScope.of(context);
    return IgnorePointer(
      child: ValueListenableBuilder<Duration>(
        valueListenable: position,
        builder: (context, pos, _) {
          final b = grid.shownAt(pos);
          final number = countdown ?? b.number;
          final one = number == 1;
          final groupName = grid.beatsPerBar == 8 ? '八拍' : '四拍';
          final numberStyle = TextStyle(
            color: one ? Colors.black : Colors.white,
            fontSize: compact ? 22 : 34,
            height: 1,
            fontWeight: FontWeight.w900,
            fontFamily: skin.displayFont,
            fontFamilyFallback: skin.displayFallback,
            fontFeatures: const [FontFeature.tabularFigures()],
          );
          return Opacity(
            opacity: compact ? 0.65 : 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  compact ? 6 : 8,
                  compact ? 4 : 6,
                  compact ? 10 : 12,
                  compact ? 4 : 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: compact ? 32 : 46,
                      height: compact ? 32 : 46,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: one ? skin.colorB : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text('$number', style: numberStyle),
                    ),
                    if (countdown != null || b.bar >= 1) ...[
                      const SizedBox(width: 8),
                      Text(
                        countdown != null ? '预备' : '第 ${b.bar} 个$groupName',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: compact ? 11 : 13,
                          fontFamily: skin.displayFont,
                          fontFamilyFallback: skin.displayFallback,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 跟拍设置：视频从当前位置播放，用户跟着音乐每拍敲一下。
/// 每下记录的是视频位置，所以任何速度下得出的都是原速 BPM。
class TapAlongPanel extends StatefulWidget {
  const TapAlongPanel({
    super.key,
    required this.engine,
    required this.beatsPerBar,
    required this.onDone,
    required this.onCancel,
  });

  final PracticeEngine engine;
  final int beatsPerBar;
  final ValueChanged<BeatGrid> onDone;
  final VoidCallback onCancel;

  @override
  State<TapAlongPanel> createState() => _TapAlongPanelState();
}

class _TapAlongPanelState extends State<TapAlongPanel> {
  final List<Duration> _taps = [];
  final Stopwatch _wall = Stopwatch()..start();
  Duration _lastTapWall = Duration.zero;
  TapFit? _fit;

  /// 用户点了 ×2 / ÷2 后的修正倍数。
  double _factor = 1;
  bool _flash = false;

  static const Duration _newRoundGap = Duration(seconds: 3);

  @override
  void initState() {
    super.initState();
    widget.engine.playFree();
  }

  void _tap() {
    final now = _wall.elapsed;
    // 停了 3 秒以上再敲，算新的一轮。
    if (_taps.isNotEmpty && now - _lastTapWall > _newRoundGap) {
      _taps.clear();
      _factor = 1;
    }
    _lastTapWall = now;
    _taps.add(widget.engine.positionNow);
    HapticFeedback.lightImpact();
    setState(() {
      _fit = fitTaps(_taps, beatsPerBar: widget.beatsPerBar);
      _flash = true;
    });
    Future<void>.delayed(const Duration(milliseconds: 90), () {
      if (mounted) setState(() => _flash = false);
    });
  }

  BeatGrid? get _result {
    final fit = _fit;
    if (fit is! TapFitOk) return null;
    if (_factor == 1) return fit.grid;
    // ×2 / ÷2：起拍点不变，拍子变密或变稀。
    return fit.grid.copyWith(bpm: (fit.grid.bpm * _factor * 10).round() / 10);
  }

  bool get _resultInRange {
    final r = _result;
    return r != null && r.bpm >= kMinBpm && r.bpm <= kMaxBpm;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skin = SkinScope.of(context);
    final fit = _fit;
    final result = _result;
    final String status;
    if (_taps.isEmpty) {
      status = '跟着音乐，每一拍点一下下面的大按钮';
    } else if (fit is TapFitTooFew || _taps.length < kMinTaps) {
      status = '已敲 ${_taps.length} 下，至少敲 $kMinTaps 下';
    } else if (fit is TapFitUnstable) {
      status = '节奏不稳定，停 3 秒后重新敲';
    } else if (result != null && !_resultInRange) {
      status =
          'BPM ${result.bpm.toStringAsFixed(1)} 超出 40～240，'
          '可能敲成了半拍或双拍，试试 ×2 或 ÷2';
    } else if (result != null) {
      final ok = fit as TapFitOk;
      status =
          'BPM ${result.bpm.toStringAsFixed(1)}　'
          '已敲 ${_taps.length} 下'
          '${ok.dropped > 0 ? '（${ok.dropped} 下敲偏了，已忽略）' : ''}';
    } else {
      status = '';
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('跟拍设置节拍', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            status,
            style: theme.textTheme.bodyMedium?.copyWith(color: skin.muted),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 150,
            child: Material(
              color: _flash
                  ? skin.primary
                  : skin.primary.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(skin.radius + 6),
              child: InkWell(
                borderRadius: BorderRadius.circular(skin.radius + 6),
                // 按下就记，比抬起更跟手。
                onTapDown: (_) => _tap(),
                child: Center(
                  child: Text(
                    _taps.isEmpty ? '敲这里' : '${_taps.length}',
                    style: TextStyle(
                      fontSize: 44,
                      fontWeight: FontWeight.w900,
                      color: _flash ? Colors.white : skin.primary,
                      fontFamily: skin.displayFont,
                      fontFamilyFallback: skin.displayFallback,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              OutlinedButton(
                onPressed: fit is TapFitOk
                    ? () => setState(() => _factor /= 2)
                    : null,
                child: const Text('÷2'),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: fit is TapFitOk
                    ? () => setState(() => _factor *= 2)
                    : null,
                child: const Text('×2'),
              ),
              const Spacer(),
              TextButton(onPressed: widget.onCancel, child: const Text('取消')),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _resultInRange && _taps.length >= kMinTaps
                    ? () => widget.onDone(_result!)
                    : null,
                child: const Text('完成'),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '第一下敲在"1"上，之后的"1"会自动排好；不对也可以在设置里校准。'
              '慢放时更容易敲准，结果仍是原速 BPM。',
              style: theme.textTheme.bodySmall?.copyWith(color: skin.muted),
            ),
          ),
        ],
      ),
    );
  }
}

/// 设置面板里的"节拍"区域。
class BeatSettingsSection extends StatelessWidget {
  const BeatSettingsSection({
    super.key,
    required this.beat,
    required this.engine,
    required this.click,
    required this.onStartTapAlong,
    required this.onAutoDetect,
    required this.onCancelDetect,
  });

  final BeatController beat;
  final PracticeEngine engine;
  final ClickSound click;
  final VoidCallback onStartTapAlong;

  /// FEAT-04：开始自动识别（已经确认过覆盖）。
  final VoidCallback onAutoDetect;

  /// 取消正在进行的识别（修订 V7）。
  final VoidCallback onCancelDetect;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([beat, click, StartLatencyTracker.instance]),
      builder: (context, _) => _build(context),
    );
  }

  Widget _build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final grid = beat.grid;
    final s = beat.settings;
    void setGrid(BeatGrid? g) {
      if (g != null) beat.setGrid(g);
    }

    void setS(MetronomeSettings next) => beat.updateSettings(next);
    final soundEngine = click.engine;
    // 当前输出方式（外放 / 有线 / 蓝牙）的提前量，分开存（OPT-07 3.2）。
    final out = StartLatencyTracker.instance;
    final output = out.output;
    final lead = out.leadFor(s, soundEngine);
    final maxLead = MetronomeSettings.maxLeadMs(output);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                grid == null
                    ? (beat.detecting || beat.detectPending ? '正在识别节拍…' : '未设置')
                    : 'BPM ${grid.bpm.toStringAsFixed(1)} · '
                          '${grid.beatsPerBar} 拍一组',
                style: theme.textTheme.titleMedium,
              ),
            ),
            if (grid != null)
              TextButton(
                onPressed: () => beat.setGrid(null),
                child: const Text('清除'),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            FilledButton.tonal(
              onPressed: onStartTapAlong,
              child: Text(grid == null ? '跟拍设置' : '重新跟拍'),
            ),
            OutlinedButton(
              onPressed: beat.detecting || beat.detectPending
                  ? null
                  : () => _autoDetect(context),
              child: Text(beat.detecting ? '正在识别…' : '自动识别'),
            ),
            if (beat.detecting && beat.detectSlow)
              TextButton(onPressed: onCancelDetect, child: const Text('取消')),
          ],
        ),
        if (beat.detecting && beat.detectSlow)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            // OPT-06：进度只刷新这一小块，不让整个设置面板跟着重建。
            child: ValueListenableBuilder<int>(
              valueListenable: beat.detectProgressListenable,
              builder: (context, p, _) =>
                  LinearProgressIndicator(value: p / 100),
            ),
          ),
        if (beat.detecting && (grid != null || beat.detectSlow))
          ValueListenableBuilder<int>(
            valueListenable: beat.detectProgressListenable,
            builder: (context, p, _) => _hint(
              '${grid == null ? '正在识别节拍' : '正在重新识别节拍'}…'
              '${beat.detectSlow ? '$p%' : ''}',
              muted,
              theme,
            ),
          )
        else if (beat.detectPending)
          _hint('已识别，这一遍结束后生效（暂停也会马上生效）。', muted, theme),
        if (grid == null &&
            !beat.detecting &&
            !beat.detectPending &&
            beat.detected != null)
          _hint(detectFailMessage(beat.detected!), muted, theme)
        else if (grid == null)
          _hint('播放时跟着音乐敲出拍子，就能打开节拍器、显示当前拍，按拍倒计时也会用它。', muted, theme)
        else if (beat.autoConfidence == 'medium')
          _hint(
            // OPT-06 U1：给"中"多半是因为速度可能差一倍，先教怎么改速度，再说"1"。
            '自动识别，建议核对：打开节拍器听报数。快了或慢了一倍，点下面的 BPM 数字改成一半或两倍；'
            '该念"一"的地方不是"一"，用"\'1\'不对？"改。',
            theme.colorScheme.tertiary,
            theme,
          )
        else if (beat.autoConfidence == 'oneUnsure')
          _hint(
            '自动识别，"1"可能不对：播放时听一下报数，不对就用下面的"\'1\'不对？"改。',
            theme.colorScheme.tertiary,
            theme,
          )
        else if (beat.autoConfidence == 'high')
          _hint('自动识别。"1"不对的话用下面的"\'1\'不对？"改。', muted, theme)
        else if (beat.legacy)
          _hint('拍子位置可能不准（旧版本只记了 BPM），建议重新跟拍。', muted, theme),
        if (grid != null) ...[
          _row("'1'不对？", [
            for (var k = 1; k <= grid.beatsPerBar; k++)
              _digit(k, () => setGrid(moveOneTo(grid, k))),
          ]),
          _hint('播放时听报数：该念"一"的那一拍现在念几，就点几。', muted, theme),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.tonal(
                onPressed: () => setGrid(grid.downbeatAt(engine.positionNow)),
                child: const Text('这里是 1'),
              ),
              OutlinedButton(
                onPressed: () => setGrid(grid.shiftOne(-1)),
                child: const Text('1 往前挪一拍'),
              ),
              OutlinedButton(
                onPressed: () => setGrid(grid.shiftOne(1)),
                child: const Text('1 往后挪一拍'),
              ),
            ],
          ),
          _row('BPM', [
            _small('−1', () => setGrid(grid.withBpm(grid.bpm - 1))),
            _small('−0.1', () => setGrid(grid.withBpm(grid.bpm - 0.1))),
            TextButton(
              onPressed: () => _editBpm(context, grid),
              child: Text(grid.bpm.toStringAsFixed(1)),
            ),
            _small('+0.1', () => setGrid(grid.withBpm(grid.bpm + 0.1))),
            _small('+1', () => setGrid(grid.withBpm(grid.bpm + 1))),
          ]),
          _row('拍子位置', [
            _small(
              '−50ms',
              () => setGrid(grid.nudge(const Duration(milliseconds: -50))),
            ),
            _small(
              '−10',
              () => setGrid(grid.nudge(const Duration(milliseconds: -10))),
            ),
            _small(
              '+10',
              () => setGrid(grid.nudge(const Duration(milliseconds: 10))),
            ),
            _small(
              '+50ms',
              () => setGrid(grid.nudge(const Duration(milliseconds: 50))),
            ),
          ]),
          _row('每组', [
            ChoiceChip(
              label: const Text('8 拍'),
              selected: grid.beatsPerBar == 8,
              onSelected: (_) => setGrid(grid.copyWith(beatsPerBar: 8)),
            ),
            const SizedBox(width: 8),
            ChoiceChip(
              label: const Text('4 拍'),
              selected: grid.beatsPerBar == 4,
              onSelected: (_) => setGrid(grid.copyWith(beatsPerBar: 4)),
            ),
          ]),
        ],
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('节拍器'),
          subtitle: grid == null ? const Text('先设置节拍') : null,
          value: s.enabled && grid != null,
          onChanged: grid == null ? null : (v) => setS(s.copyWith(enabled: v)),
        ),
        if (click.status == ClickStatus.failed)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              ClickSound.failedMessage,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          )
        else if (click.status == ClickStatus.loading)
          _hint('节拍器声音载入中…', muted, theme),
        _row('声音', [
          ChoiceChip(
            label: const Text('报数'),
            selected: s.sound == MetronomeSound.voice,
            onSelected: (_) => setS(s.copyWith(sound: MetronomeSound.voice)),
          ),
          const SizedBox(width: 8),
          ChoiceChip(
            label: const Text('嗒嗒声'),
            selected: s.sound == MetronomeSound.click,
            onSelected: (_) => setS(s.copyWith(sound: MetronomeSound.click)),
          ),
        ]),
        if (s.sound == MetronomeSound.voice &&
            click.status == ClickStatus.ready &&
            !click.hasVoice)
          _hint('报数声音没有载入，先用嗒嗒声代替。', muted, theme)
        else if (s.sound == MetronomeSound.voice)
          _hint('每拍念出拍号："一、二……八"（4 拍一组念到"四"）。', muted, theme),
        _percentRow('节拍器音量', s.volume, (v) => setS(s.copyWith(volume: v))),
        _percentRow(
          '音乐音量',
          s.musicVolume,
          (v) => setS(s.copyWith(musicVolume: v)),
        ),
        _hint('节拍器开着时视频声音的大小。听不清拍子就把音乐调小。', muted, theme),
        ClickPreviewButton(click: click, volume: s.volume),
        _row('重音', [
          ChoiceChip(
            label: const Text('"1"和"5"'),
            selected: s.accent == AccentMode.oneAndFive,
            onSelected: (_) => setS(s.copyWith(accent: AccentMode.oneAndFive)),
          ),
          const SizedBox(width: 8),
          ChoiceChip(
            label: const Text('只有"1"'),
            selected: s.accent == AccentMode.oneOnly,
            onSelected: (_) => setS(s.copyWith(accent: AccentMode.oneOnly)),
          ),
        ]),
        _row(
          '${soundEngine == 'track' ? '提前·兼容' : '声音提前'}·${AudioOutput.label(output)}',
          [
          IconButton(
            icon: const Icon(Icons.remove),
            tooltip: '晚 10 毫秒',
            onPressed: lead <= MetronomeSettings.minLeadMs
                ? null
                : () => setS(s.withLeadFor(soundEngine, lead - 10, output: output)),
          ),
          SizedBox(
            width: 70,
            child: Text(
              '${lead > 0 ? '+' : ''}$lead ms',
              textAlign: TextAlign.center,
            ),
          ),
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: '提前 10 毫秒',
            onPressed: lead >= maxLead
                ? null
                : () => setS(s.withLeadFor(soundEngine, lead + 10, output: output)),
          ),
          TextButton(
            onPressed: () {
              // 校准时视频停下（OPT-04 R10）。循环练习中算停下（OPT-11 2.1 表里的③，取代 OPT-04
              // 5.1）：遍数、速度、第几步留着，校准完人要走回去，再点播放从这一遍的起点先倒计时。
              // 自由播放的照旧暂停；倒计时、休息中就停下。
              if (engine.phase == PracticePhase.playing && !engine.looping) {
                engine.togglePlay();
              } else if (engine.phase == PracticePhase.playing ||
                  engine.phase == PracticePhase.countdown ||
                  engine.phase == PracticePhase.resting) {
                engine.stop();
              }
              showDialog<void>(
                context: context,
                barrierDismissible: false,
                builder: (_) => CalibrateDialog(beat: beat, click: click),
              );
            },
            child: const Text('校准'),
          ),
        ]),
        _hint('节拍器听起来比画面晚，就往 + 调（蓝牙通常要多调一些，最多 +500ms）。标准方式和兼容方式、外放 / 有线耳机 / 蓝牙都分别记住。', muted, theme),
        if (click.switchedEngine)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              click.engine == 'track'
                  ? '已换用兼容发声，节拍如果对不准，请重新调“声音提前量”'
                  : '已换用标准发声，节拍如果对不准，请重新调“声音提前量”',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.tertiary,
              ),
            ),
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('画面上显示当前拍'),
          value: s.showBeat,
          onChanged: (v) => setS(s.copyWith(showBeat: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('兼容发声'),
          subtitle: Text(
            '试听听不到时打开，换一种方式发声'
            '${click.engine == null ? '' : '（当前：${click.engine == 'track' ? '兼容方式' : '标准方式'}）'}',
          ),
          value: s.compatSound,
          onChanged: (v) => setS(s.copyWith(compatSound: v)),
        ),
      ],
    );
  }

  Widget _percentRow(
    String label,
    double value,
    ValueChanged<double> onChanged,
  ) {
    final text = '${(value * 100).round()}%';
    return Row(
      children: [
        SizedBox(width: 72, child: Text(label)),
        Expanded(
          child: Slider(
            value: value,
            divisions: 20,
            label: text,
            onChanged: onChanged,
          ),
        ),
        SizedBox(width: 44, child: Text(text, textAlign: TextAlign.end)),
      ],
    );
  }

  /// 已经有网格时先确认再覆盖（需求 2.1）。
  Future<void> _autoDetect(BuildContext context) async {
    if (beat.grid != null) {
      final ok = await showDialog<bool>(
        context: context,
        // OPT-06：播放时弹出，不要淡入淡出——模拟器上这段过渡每次都有 100～180ms 的帧。
        animationStyle: AnimationStyle.noAnimation,
        builder: (context) => AlertDialog(
          title: const Text('重新自动识别？'),
          content: const Text('识别出结果后会覆盖现在的节拍设置（BPM、"1"的位置）。没识别出来时保留现在的设置。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('识别'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    onAutoDetect();
  }

  Future<void> _editBpm(BuildContext context, BeatGrid grid) async {
    final controller = TextEditingController(text: grid.bpm.toStringAsFixed(1));
    String? error;
    final next = await showDialog<BeatGrid>(
      context: context,
      animationStyle: AnimationStyle.noAnimation, // OPT-06：同"重新自动识别？"
      builder: (context) => StatefulBuilder(
        builder: (context, setState) {
          // 输错了就在输入框下面说，对话框不关：关掉再提示会被设置面板挡住（BUG-06 2.3）。
          void submit() {
            final value = double.tryParse(controller.text.trim());
            final next = value == null || !value.isFinite
                ? null
                : grid.withBpm(value);
            if (next != null) {
              Navigator.pop(context, next);
            } else {
              setState(() => error = 'BPM 要在 40～240 之间');
            }
          }

          return AlertDialog(
            title: const Text('输入 BPM'),
            content: TextField(
              controller: controller,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                helperText: '40～240',
                errorText: error,
              ),
              onSubmitted: (_) => submit(),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(onPressed: submit, child: const Text('确定')),
            ],
          );
        },
      ),
    );
    if (next != null) beat.setGrid(next);
  }

  static Widget _hint(String text, Color color, ThemeData theme) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Text(text, style: theme.textTheme.bodySmall?.copyWith(color: color)),
  );

  static Widget _row(String label, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Row(
      children: [
        SizedBox(width: 72, child: Text(label)),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: children),
          ),
        ),
      ],
    ),
  );

  /// "'1'不对？"的数字按钮：窄一点，8 个一行放得下。
  static Widget _digit(int k, VoidCallback onPressed) => SizedBox(
    width: 34,
    child: TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        minimumSize: const Size(34, 36),
        padding: EdgeInsets.zero,
      ),
      child: Text('$k'),
    ),
  );

  static Widget _small(String text, VoidCallback onPressed) => TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      minimumSize: const Size(0, 36),
      padding: const EdgeInsets.symmetric(horizontal: 8),
    ),
    child: Text(text),
  );
}

/// "试听"按钮（BUG-02）：不播视频，按当前音量响重音、次重音、轻音各一声。
/// 播放失败时在按钮旁提示，方便区分"系统没出声"和"被音乐盖住"。
class ClickPreviewButton extends StatefulWidget {
  const ClickPreviewButton({
    super.key,
    required this.click,
    required this.volume,
  });

  final ClickSound click;
  final double volume;

  @override
  State<ClickPreviewButton> createState() => _ClickPreviewButtonState();
}

class _ClickPreviewButtonState extends State<ClickPreviewButton> {
  bool _playing = false;
  String? _result;
  bool _failed = false;

  Future<void> _preview() async {
    setState(() {
      _playing = true;
      _result = null;
    });
    final ok = await widget.click.preview(widget.volume);
    if (!mounted) return;
    setState(() {
      _playing = false;
      _failed = !ok;
      _result = ok
          ? (widget.volume <= 0
                ? '节拍器音量是 0，调大再试'
                : '应该听到了${widget.click.effectiveSound == MetronomeSound.voice ? '"一、二、三、四"' : ' 高、中、低 三声'}。'
                      '听不到就调大手机媒体音量，或打开下面的"兼容发声"')
          : ClickSound.failedMessage;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          OutlinedButton.icon(
            onPressed: _playing ? null : _preview,
            icon: const Icon(Icons.volume_up),
            label: Text(_playing ? '试听中…' : '试听'),
          ),
          const SizedBox(width: 12),
          if (_result != null)
            Expanded(
              child: Text(
                _result!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: _failed
                      ? theme.colorScheme.error
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 声音提前量校准（OPT-04 3.1，代替 FEAT-03 2.6 的敲屏幕）：听两声对齐。
///
/// 一打开就同时放参考声（600Hz 左右的木鱼声"笃"，用和视频同一种播放器，OPT-05）和节拍器（当前选的声音），
/// 用户拖滑块调提前量，调到两声合成一声，点"用这个值"写入当前发声方式的提前量。
/// 打开前视频已经暂停，校准不动视频的位置和速度。
class CalibrateDialog extends StatefulWidget {
  const CalibrateDialog({
    super.key,
    required this.beat,
    required this.click,
    this.reference,
    this.latency,
    this.mic,
  });

  final BeatController beat;
  final ClickSound click;

  /// 放参考声的播放器，不传就用 video_player（测试时传假的）。
  final ReferencePort? reference;

  /// 本机起播延迟（OPT-05 3.3，底部小字显示），不传就用全 App 共用的那个。
  final StartLatencyTracker? latency;

  /// 自动校准用的录音（FEAT-05），不传就用原生端的（测试时传假的）。
  final MicPort? mic;

  @override
  State<CalibrateDialog> createState() => _CalibrateDialogState();
}

class _CalibrateDialogState extends State<CalibrateDialog> {
  final Stopwatch _clock = Stopwatch()..start();
  late final MetronomeDriver _driver = MetronomeDriver(
    widget.click.play,
    soundLead: widget.click.leadFor,
  );

  /// 打开时的输出方式：校准结果只写进它（OPT-07 3.2）。
  late final String _output = _latency.output;
  late final CalibrationSession _session = CalibrationSession(
    reference: widget.reference ?? VideoReferencePort(),
    driver: _driver,
    settings: () => widget.beat.settings,
    clock: () => _clock.elapsed,
    leadMs: _latency.leadFor(widget.beat.settings, widget.click.engine),
    maxMs: MetronomeSettings.maxLeadMs(_output),
  );
  Timer? _frames;
  bool _failed = false;

  StartLatencyTracker get _latency =>
      widget.latency ?? StartLatencyTracker.instance;

  @override
  void initState() {
    super.initState();
    _latency.addListener(_onLatency);
    _latency.refreshOutput();
    _start();
  }

  void _onLatency() {
    if (mounted) setState(() {});
  }

  /// "本机起播延迟约 X ms（最近 N 次）"，跳回的另外写（OPT-05 3.3）。
  String _latencyText() {
    final t = _latency;
    String part(StartKind kind) {
      final n = t.count(kind);
      final ms = t.estimate(kind).inMilliseconds;
      return n == 0 ? '约 $ms ms（还没量过，默认值）' : '约 $ms ms（最近 $n 次）';
    }

    return '本机起播延迟${part(StartKind.resume)}；'
        'AB 跳回${part(StartKind.seek)}；'
        '${AudioOutput.label(t.output)}';
  }

  Future<void> _start() async {
    widget.click.setActive(true);
    try {
      await _session.start();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
      return;
    }
    if (!mounted) {
      await _session.stop();
      return;
    }
    _frames = Timer.periodic(
      const Duration(milliseconds: 10),
      (_) => _session.frame(),
    );
    setState(() {});
  }

  @override
  void dispose() {
    _latency.removeListener(_onLatency);
    _frames?.cancel();
    if (_micRunning) {
      // 自动校准到一半关掉：马上停止录音、换回原来的声音。
      unawaited(_mic.stop().then((_) {}, onError: (Object _) {}));
      _restoreSound();
    }
    unawaited(_session.stop());
    _driver.dispose();
    widget.click.setActive(false);
    super.dispose();
  }

  // ---------------------------------------------------------------- 自动校准（FEAT-05）

  late final MicPort _mic = widget.mic ?? NativeMicPort();
  bool _micRunning = false;
  String? _micText;
  bool _micOk = false;
  MetronomeSound? _soundBeforeAuto;

  /// 点"自动校准"：要录音权限，放 16 下"嗒"同时录音，算出提前量放到滑块上（不直接保存）。
  Future<void> _auto() async {
    if (_micRunning || !_session.running) return;
    setState(() {
      _micRunning = true;
      _micText = null;
      _micOk = false;
    });
    MicPermission p;
    try {
      p = await _mic.permission();
    } catch (_) {
      p = MicPermission.denied;
    }
    if (!mounted) return;
    if (p != MicPermission.granted) {
      setState(() {
        _micRunning = false;
        _micText = p == MicPermission.blocked
            ? '没有录音权限，自动校准用不了。要用的话请在系统设置里允许本应用使用"麦克风"；'
                  '下面的"听两声对齐"照常可用。'
            : '没有录音权限，自动校准用不了。可以再点一次并允许，或者用下面的"听两声对齐"。';
      });
      return;
    }
    // 用嗒嗒声量（起音尖），量完换回原来的声音。
    _soundBeforeAuto = widget.click.sound;
    widget.click.setSound(MetronomeSound.click);
    final lead = _session.leadMs;
    MicResult? r;
    var broken = false;
    try {
      r = await _session.runAuto(_mic);
    } catch (e) {
      debugPrint('mic calibrate failed: $e');
      TestLog.instance.add(TestLog.calibrate, '自动校准出错：$e');
      broken = true;
    } finally {
      _restoreSound();
    }
    // X2：校准中途输出设备变了（连上 / 断开蓝牙、插拔耳机），量的就不是这种输出方式，这次作废。
    await _latency.refreshOutput();
    final switched = _latency.output != _output;
    if (!mounted) return;
    debugPrint('mic calibrate output=$_output lead=${lead}ms $r');
    TestLog.instance.add(
      TestLog.calibrate,
      '自动校准 output=${AudioOutput.kindOf(_output)} lead=${lead}ms $r',
    );
    setState(() {
      _micRunning = false;
      if (switched && r != null) {
        _micText = '校准时声音输出变了（现在是${AudioOutput.label(_latency.output)}），这次结果作废。'
            '请关掉校准页重新打开，再自动校准一次。';
        return;
      }
      if (r == null) {
        if (broken) _micText = '录音没能开始，请再试一次，或者用下面的"听两声对齐"。';
        return;
      }
      if (!r.ok) {
        _micText = _micFailText(r);
        return;
      }
      final raw = micLeadMs(lead, r).round();
      final v = snapCalibrateMs(raw, max: _session.maxMs);
      _session.leadMs = v;
      _micOk = true;
      final over = raw > _session.maxMs || raw < kCalibrateMinMs;
      _micText =
          '测得提前 ${v > 0 ? '+' : ''}$v 毫秒'
          '${over ? '（测到 $raw 毫秒，超出范围）' : ''}，已放到下面的滑块上，'
          '可以听一下；点"用这个值"保存。';
    });
  }

  void _restoreSound() {
    final s = _soundBeforeAuto;
    _soundBeforeAuto = null;
    if (s != null) widget.click.setSound(s);
  }

  /// 没量出来时的提示（需求 2.1、2.3）。不写入任何值。
  String _micFailText(MicResult r) {
    if (r.failure == MicFailure.outOfRange) {
      return '偏差太大，先用"听两声对齐"粗调再自动校准。';
    }
    if (r.failure == MicFailure.tooFew && _output != AudioOutput.speaker) {
      return '没录到节拍器的声音。戴耳机时麦克风听不到耳机里的声音：把耳机贴近手机麦克风再试，'
          '或者用下面的"听两声对齐"。';
    }
    return '环境太吵或声音太小，再试一次，或者用下面的"听两声对齐"。';
  }

  void _apply() {
    TestLog.instance.add(
      TestLog.calibrate,
      '用这个值 ${_session.leadMs}ms（${widget.click.engine}，'
      '${AudioOutput.kindOf(_output)}）',
    );
    final s = widget.beat.settings;
    widget.beat.updateSettings(
      s.withLeadFor(widget.click.engine, _session.leadMs, output: _output),
    );
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final engine = widget.click.engine;
    final saved = widget.beat.settings.leadMsFor(
      engine,
      output: _output,
      bluetoothDefaultMs: _latency.bluetoothDefaultMs,
    );
    final maxMs = _session.maxMs;
    final lead = _session.leadMs;
    final voice = widget.click.effectiveSound == MetronomeSound.voice;
    final failed = _failed || widget.click.status == ClickStatus.failed;
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

    return AlertDialog(
      // 加了自动校准以后内容变高，小屏手机上要能滚动（FEAT-05）。
      scrollable: true,
      title: Text(engine == 'track' ? '校准声音提前量（兼容方式）' : '校准声音提前量'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 结果只写进这种输出方式（OPT-07 3.2）。
          Text(
            '当前：${AudioOutput.label(_output)}'
            '${AudioOutput.isBluetooth(_output) ? '（最多 +$maxMs 毫秒）' : ''}',
            key: const ValueKey('calibrateOutput'),
            style: muted,
          ),
          const SizedBox(height: 8),
          if (failed)
            Text(
              _failed ? '参考声放不出来，请关掉对话框再试一次。' : ClickSound.failedMessage,
              style: theme.textTheme.bodyMedium,
            )
          else ...[
            // 自动校准放在前面，作为首选（FEAT-05 2.1）。
            FilledButton.tonalIcon(
              key: const ValueKey('micCalibrate'),
              onPressed: _session.running && !_micRunning ? _auto : null,
              icon: const Icon(Icons.mic),
              label: Text(_micRunning ? '正在测…' : '自动校准（约 10 秒）'),
            ),
            const SizedBox(height: 4),
            Text(
              _micRunning
                  ? '请保持安静，${_output == AudioOutput.speaker
                        ? '手机放着别动'
                        : _output == AudioOutput.wired
                        ? '把耳机贴近手机麦克风'
                        : '手机放在音箱旁边（蓝牙耳机请贴近手机麦克风）'}。'
                  : '手机自己放一串"嗒"并录音，算出提前量。录音只用来测声音的延迟，不保存、不上传。'
                        '${_output == AudioOutput.wired ? '戴有线耳机时请把耳机贴近手机麦克风。' : ''}',
              style: muted,
            ),
            if (_micRunning)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: LinearProgressIndicator(),
              ),
            if (_micText != null) ...[
              const SizedBox(height: 6),
              Text(
                _micText!,
                key: const ValueKey('micResult'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: _micOk ? null : theme.colorScheme.error,
                ),
              ),
            ],
            const Divider(height: 24),
            Text('或者：听两声对齐', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
              '两声没对齐时会听到"啪啦"的双响，调到只听到一声。',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 4),
            Text(
              '短促、音比较低的"笃"（像敲木鱼）是参考声，和视频声音同步；另一个是节拍器'
              '（${voice ? '报数' : '音更高的"嗒"'}）。节拍器听起来比"笃"晚，就往 + 拖。'
              '分不清时用下面的开关单独听一路。最好用平时练习时的耳机或外放。',
              style: muted,
            ),
            const SizedBox(height: 8),
            SegmentedButton<CalibrateListen>(
              segments: [
                for (final l in CalibrateListen.values)
                  ButtonSegment(value: l, label: Text(l.label)),
              ],
              selected: {_session.listen},
              showSelectedIcon: false,
              onSelectionChanged: _micRunning
                  ? null
                  : (v) => setState(() => _session.listen = v.first),
            ),
            const SizedBox(height: 16),
            Text(
              '${lead > 0 ? '+' : ''}$lead 毫秒',
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall,
            ),
            Slider(
              value: lead.toDouble(),
              min: kCalibrateMinMs.toDouble(),
              max: maxMs.toDouble(),
              divisions: (maxMs - kCalibrateMinMs) ~/ kCalibrateStepMs,
              label: '${lead > 0 ? '+' : ''}$lead',
              onChanged: _session.running && !_micRunning
                  ? (v) => setState(() => _session.leadMs = v.round())
                  : null,
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  icon: const Icon(Icons.remove),
                  tooltip: '晚 5 毫秒',
                  onPressed: _session.running && !_micRunning
                      ? () => setState(
                          () => _session.leadMs = lead - kCalibrateStepMs,
                        )
                      : null,
                ),
                Text('原来是 ${saved > 0 ? '+' : ''}$saved 毫秒', style: muted),
                IconButton(
                  icon: const Icon(Icons.add),
                  tooltip: '提前 5 毫秒',
                  onPressed: _session.running && !_micRunning
                      ? () => setState(
                          () => _session.leadMs = lead + kCalibrateStepMs,
                        )
                      : null,
                ),
              ],
            ),
            if (!_session.running)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: LinearProgressIndicator(),
              ),
          ],
          // 诊断用（OPT-05 3.3）：真机验收、反馈问题时截图。
          const SizedBox(height: 12),
          Text(
            _latencyText(),
            key: const ValueKey('startLatencyInfo'),
            style: muted?.copyWith(fontSize: 11),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _session.running && !failed && !_micRunning
              ? _apply
              : null,
          child: const Text('用这个值'),
        ),
      ],
    );
  }
}
