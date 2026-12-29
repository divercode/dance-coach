import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../beat/beat_widgets.dart';
import '../beat/eights.dart';
import '../beat/metronome.dart';
import '../models.dart';
import '../native_bridge.dart';
import '../practice_engine.dart';
import '../remote/remote_controller.dart';
import '../remote/remote_panel.dart';
import '../skin/skin_widgets.dart';
import '../store.dart';
import '../test_log.dart';

/// 练习设置：节拍、循环、倒计时、渐进加速。改动立即生效。
class SettingsSheet extends StatefulWidget {
  const SettingsSheet({
    super.key,
    required this.engine,
    required this.beat,
    required this.click,
    required this.bigBoard,
    required this.remote,
    this.toTrainer = false,
    required this.onStartTapAlong,
    required this.onAutoDetect,
    required this.onCancelDetect,
    this.testInfo,
  });

  final PracticeEngine engine;
  final BeatController beat;

  /// 节拍器声音：试听、显示载入状态（BUG-02）。
  final ClickSound click;

  /// 全屏大字板用特大号（FEAT-06 2.4），改了马上生效。
  final ValueNotifier<bool> bigBoard;

  /// 遥控器（FEAT-08 2.6）：点“遥控器”打开的面板用它试键、改音量键开关。
  final RemoteController remote;

  /// 打开时直接停在“渐进加速”那一组，不从头开始（BUG-06 2.7）。
  final bool toTrainer;

  /// 关掉设置面板，开始跟拍。
  final VoidCallback onStartTapAlong;

  /// FEAT-04：点"自动识别"（覆盖前的确认在节拍区域里做）。
  final VoidCallback onAutoDetect;

  /// 取消正在进行的识别。
  final VoidCallback onCancelDetect;

  /// 复制测试记录时的现场情况（OPT-13）："声音""现在的视频"。
  final Map<String, String> Function()? testInfo;

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  PracticeEngine get engine => widget.engine;

  final _trainerTitle = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (!widget.toTrainer) return;
    // 面板里的内容第一帧就全部排好了，直接跳过去：升上来时已经停在那一组。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final title = _trainerTitle.currentContext;
      if (title != null) Scrollable.ensureVisible(title);
    });
  }

  void _set(PracticeConfig next) => engine.updateConfig(next);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([engine, widget.beat]),
      builder: (context, _) {
        final c = engine.config;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _SectionTitle('界面风格'),
                const SizedBox(height: 4),
                const SkinPicker(),
                ValueListenableBuilder<bool>(
                  valueListenable: widget.bigBoard,
                  builder: (context, large, _) => SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('全屏大字'),
                    subtitle: const Text('站得更远时打开，数字会挡住更多画面'),
                    value: large,
                    onChanged: (v) {
                      widget.bigBoard.value = v;
                      Store.saveBigBoard(v);
                    },
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('遥控器'),
                  subtitle: const Text('用自拍器、翻页笔、键盘控制，不用走回来点屏幕'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => showRemotePanel(context, widget.remote),
                ),
                const SizedBox(height: 8),
                const _SectionTitle('节拍'),
                BeatSettingsSection(
                  beat: widget.beat,
                  click: widget.click,
                  engine: engine,
                  onStartTapAlong: widget.onStartTapAlong,
                  onAutoDetect: widget.onAutoDetect,
                  onCancelDetect: widget.onCancelDetect,
                ),
                const _SectionTitle('循环'),
                _repeatRow(c),
                const _FieldLabel('分解练习（按八拍拆开练）'),
                SegmentedButton<DrillMode>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: DrillMode.off, label: Text('关')),
                    ButtonSegment(value: DrillMode.each, label: Text('逐个八拍')),
                    ButtonSegment(value: DrillMode.build, label: Text('累加')),
                  ],
                  selected: {c.drillMode},
                  onSelectionChanged: (s) =>
                      _set(c.copyWith(drillMode: s.first)),
                ),
                _drillHint(context, c),
                const _FieldLabel('设 A/B 点时对齐到'),
                SegmentedButton<SnapMode>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: SnapMode.one, label: Text('"1"')),
                    ButtonSegment(value: SnapMode.beat, label: Text('最近的拍子')),
                    ButtonSegment(value: SnapMode.off, label: Text('不对齐')),
                  ],
                  selected: {c.snapMode},
                  onSelectionChanged: (s) =>
                      _set(c.copyWith(snapMode: s.first)),
                ),
                if (widget.beat.grid == null && c.snapMode != SnapMode.off)
                  _note(context, '没设节拍时不对齐。'),
                _SliderRow(
                  label: '每遍之间休息',
                  valueText: c.restSeconds == 0 ? '不休息' : '${c.restSeconds} 秒',
                  value: c.restSeconds.toDouble(),
                  min: 0,
                  max: 30,
                  divisions: 30,
                  onChanged: (v) => _set(c.copyWith(restSeconds: v.round())),
                ),
                _SliderRow(
                  label: '提前进入',
                  valueText: c.leadInSeconds == 0
                      ? '从 A 点开始'
                      : 'A 点前 ${c.leadInSeconds.toStringAsFixed(1)} 秒',
                  value: c.leadInSeconds,
                  min: 0,
                  max: 4,
                  divisions: 8,
                  onChanged: (v) => _set(c.copyWith(leadInSeconds: v)),
                ),
                const _FieldLabel('重复次数用完后'),
                SegmentedButton<EndAction>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                      value: EndAction.stopAtB,
                      label: Text('停在 B 点'),
                    ),
                    ButtonSegment(
                      value: EndAction.backToA,
                      label: Text('回到 A 点'),
                    ),
                    ButtonSegment(
                      value: EndAction.continuePlaying,
                      label: Text('继续播'),
                    ),
                  ],
                  selected: {c.endAction},
                  onSelectionChanged: (s) =>
                      _set(c.copyWith(endAction: s.first)),
                ),
                const _SectionTitle('倒计时'),
                SegmentedButton<CountdownType>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: CountdownType.off, label: Text('关')),
                    ButtonSegment(
                      value: CountdownType.seconds,
                      label: Text('按秒'),
                    ),
                    ButtonSegment(
                      value: CountdownType.beats,
                      label: Text('按拍'),
                    ),
                  ],
                  selected: {c.countdownType},
                  onSelectionChanged: (s) =>
                      _set(c.copyWith(countdownType: s.first)),
                ),
                if (c.countdownType == CountdownType.seconds)
                  _ChoiceRow<int>(
                    label: '时长',
                    options: const {3: '3 秒', 5: '5 秒', 10: '10 秒'},
                    selected: c.countdownSeconds,
                    onSelected: (v) => _set(c.copyWith(countdownSeconds: v)),
                  ),
                if (c.countdownType == CountdownType.beats) ...[
                  _ChoiceRow<int>(
                    label: '长度',
                    options: const {4: '4 拍', 8: '8 拍'},
                    selected: c.countdownBeats,
                    onSelected: (v) => _set(c.copyWith(countdownBeats: v)),
                  ),
                  _bpmHint(context),
                ],
                if (c.countdownType != CountdownType.off) ...[
                  const _FieldLabel('什么时候倒计时'),
                  SegmentedButton<CountdownTrigger>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(
                        value: CountdownTrigger.everyLoop,
                        label: Text('每一遍'),
                      ),
                      ButtonSegment(
                        value: CountdownTrigger.firstLoopOnly,
                        label: Text('仅第一遍'),
                      ),
                    ],
                    selected: {c.countdownTrigger},
                    onSelectionChanged: (s) =>
                        _set(c.copyWith(countdownTrigger: s.first)),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('滴答声'),
                    value: c.countdownSound,
                    onChanged: (v) => _set(c.copyWith(countdownSound: v)),
                  ),
                ],
                _SectionTitle('渐进加速', key: _trainerTitle),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('每练几遍自动加速'),
                  subtitle: c.trainerEnabled
                      ? Text(
                          '${formatSpeed(c.trainerStart)} → '
                          '${formatSpeed(c.trainerTarget)}，'
                          '每 ${c.trainerEveryLoops} 遍 '
                          '${c.trainerStep.toStringAsFixed(2)}',
                        )
                      : null,
                  value: c.trainerEnabled,
                  onChanged: (v) => _set(c.copyWith(trainerEnabled: v)),
                ),
                if (c.trainerEnabled) ...[
                  _SliderRow(
                    label: '起始速度',
                    valueText: formatSpeed(c.trainerStart),
                    value: c.trainerStart,
                    min: kMinSpeed,
                    max: kMaxSpeed,
                    divisions: 25,
                    onChanged: (v) =>
                        _set(c.copyWith(trainerStart: snapSpeed(v))),
                  ),
                  _SliderRow(
                    label: '目标速度',
                    valueText: formatSpeed(c.trainerTarget),
                    value: c.trainerTarget,
                    min: kMinSpeed,
                    max: kMaxSpeed,
                    divisions: 25,
                    onChanged: (v) =>
                        _set(c.copyWith(trainerTarget: snapSpeed(v))),
                  ),
                  _ChoiceRow<double>(
                    label: '每次变化',
                    options: {0.05: '0.05', 0.1: '0.10', 0.2: '0.20'},
                    selected: c.trainerStep,
                    onSelected: (v) => _set(c.copyWith(trainerStep: v)),
                  ),
                  _StepperRow(
                    label: '每几遍变一次',
                    valueText: '${c.trainerEveryLoops} 遍',
                    onMinus: c.trainerEveryLoops > 1
                        ? () => _set(
                            c.copyWith(
                              trainerEveryLoops: c.trainerEveryLoops - 1,
                            ),
                          )
                        : null,
                    onPlus: c.trainerEveryLoops < 10
                        ? () => _set(
                            c.copyWith(
                              trainerEveryLoops: c.trainerEveryLoops + 1,
                            ),
                          )
                        : null,
                  ),
                ],
                const SizedBox(height: 24),
                TestRecordRow(testInfo: widget.testInfo),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _repeatRow(PracticeConfig c) {
    final n = c.repeatCount;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _StepperRow(
          label: '重复次数',
          valueText: n == 0 ? '无限' : '$n 遍',
          // 从 1 再减就是无限。
          onMinus: n == 0 ? null : () => _set(c.copyWith(repeatCount: n - 1)),
          onPlus: n >= 99 ? null : () => _set(c.copyWith(repeatCount: n + 1)),
        ),
        _ChoiceRow<int>(
          label: '',
          options: const {0: '无限', 3: '3', 5: '5', 10: '10', 20: '20'},
          selected: n,
          onSelected: (v) => _set(c.copyWith(repeatCount: v)),
        ),
      ],
    );
  }

  /// 分解练习能不能用、会怎么练（FEAT-03 第 4 节）。
  Widget _drillHint(BuildContext context, PracticeConfig c) {
    if (c.drillMode == DrillMode.off) {
      return _note(context, '打开后按八拍把 A～B 拆成几步，一步一步练。');
    }
    final grid = widget.beat.grid;
    final group = grid?.beatsPerBar == 4 ? '四拍' : '八拍';
    if (grid == null) {
      return _note(context, '先设置节拍：分解练习要按节拍切八拍。', warn: true);
    }
    if (!engine.practiceMode) {
      return _note(context, '先设好 A、B 点（并开着循环）。', warn: true);
    }
    final n = engine.eights.length;
    if (n == 0) {
      return _note(context, '段落太短，至少要一个$group。', warn: true);
    }
    final steps = engine.drillPlan.length;
    final k = c.repeatCount == 0
        ? '每步练 ${PracticeEngine.manualDrillRepeat} 遍后停下，点"下一步"继续'
        : '每步 ${c.repeatCount} 遍';
    final text = '段落有 $n 个$group，分 $steps 步，$k。';
    if (c.drillMode == DrillMode.build && n > kLongDrillGroups) {
      return _note(context, '$text段落较长，建议拆成几段。', warn: true);
    }
    return _note(context, text);
  }

  Widget _note(BuildContext context, String text, {bool warn = false}) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          color: warn
              ? theme.colorScheme.error
              : theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _bpmHint(BuildContext context) {
    final theme = Theme.of(context);
    final grid = widget.beat.grid;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        grid == null
            ? '还没设置节拍，会改用按秒倒计时。在上面的"节拍"里跟拍设置。'
            : '按 BPM ${grid.bpm.toStringAsFixed(1)} 倒计时。',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 8),
      child: Text(
        text,
        style: theme.textTheme.titleMedium?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 6),
    child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
  );
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
  });

  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(label)),
              Text(valueText, style: theme.textTheme.titleSmall),
            ],
          ),
          Slider(
            value: value.clamp(min, max).toDouble(),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

class _StepperRow extends StatelessWidget {
  const _StepperRow({
    required this.label,
    required this.valueText,
    required this.onMinus,
    required this.onPlus,
  });

  final String label;
  final String valueText;
  final VoidCallback? onMinus;
  final VoidCallback? onPlus;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: Text(label)),
        IconButton.filledTonal(
          onPressed: onMinus,
          icon: const Icon(Icons.remove),
          tooltip: '减少',
        ),
        SizedBox(
          width: 72,
          child: Text(
            valueText,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        IconButton.filledTonal(
          onPressed: onPlus,
          icon: const Icon(Icons.add),
          tooltip: '增加',
        ),
      ],
    );
  }
}

class _ChoiceRow<T> extends StatelessWidget {
  const _ChoiceRow({
    required this.label,
    required this.options,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final Map<T, String> options;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          if (label.isNotEmpty) ...[Text(label), const SizedBox(width: 12)],
          Expanded(
            child: Wrap(
              spacing: 8,
              children: [
                for (final entry in options.entries)
                  ChoiceChip(
                    label: Text(entry.value),
                    selected: entry.key == selected,
                    onSelected: (_) => onSelected(entry.key),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "练习设置"最下面一行（OPT-13）：版本号和"复制测试记录"。
class TestRecordRow extends StatefulWidget {
  const TestRecordRow({super.key, this.testInfo});

  final Map<String, String> Function()? testInfo;

  /// 问一次就够了（版本号、型号不会变）。测试里可以清掉重问。
  static Future<AppInfo?>? _info;

  @visibleForTesting
  static void resetInfo() => _info = null;

  @override
  State<TestRecordRow> createState() => _TestRecordRowState();
}

class _TestRecordRowState extends State<TestRecordRow> {
  late final Future<AppInfo?> _info = TestRecordRow._info ??=
      NativeBridge.appInfo();
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    final info = await _info;
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final header =
        '舞蹈跟练 ${info?.version ?? '未知'}，安卓 ${info?.android ?? '未知'}，'
        '${info?.model ?? '型号未知'}，复制于 ${now.year}-${two(now.month)}-'
        '${two(now.day)} ${two(now.hour)}:${two(now.minute)}';
    var sections = const <String, String>{};
    try {
      sections = widget.testInfo?.call() ?? const {};
    } catch (_) {}
    final text = TestLog.instance.report(header: header, sections: sections);
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } catch (_) {}
    if (!mounted) return;
    // 不用提示条：面板开着时提示条会被挡住（2.1）。按钮变成"已复制"2 秒。
    setState(() => _copied = true);
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: FutureBuilder<AppInfo?>(
                future: _info,
                builder: (context, snap) => Text(
                  '版本 ${snap.data?.version ?? (snap.connectionState == ConnectionState.done ? '未知' : '…')}',
                  key: const ValueKey('app-version'),
                  style: small,
                ),
              ),
            ),
            TextButton.icon(
              key: const ValueKey('copy-test-record'),
              onPressed: _copy,
              icon: Icon(_copied ? Icons.check : Icons.content_copy, size: 18),
              label: Text(_copied ? '已复制' : '复制测试记录'),
            ),
          ],
        ),
        Text('粘贴到聊天里发给开发者。里面没有视频名字、链接和账号', style: small),
      ],
    );
  }
}
