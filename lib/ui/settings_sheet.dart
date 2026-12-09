import 'package:material_ui/material_ui.dart';

import '../models.dart';
import '../practice_engine.dart';
import '../skin/skin_widgets.dart';

/// 练习设置：循环、倒计时、渐进加速。改动立即生效。
class SettingsSheet extends StatefulWidget {
  const SettingsSheet({super.key, required this.engine});

  final PracticeEngine engine;

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  // 敲击测速需要单调时钟。
  final Stopwatch _clock = Stopwatch()..start();

  PracticeEngine get engine => widget.engine;

  void _set(PracticeConfig next) => engine.updateConfig(next);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: engine,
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
                const SizedBox(height: 8),
                const _SectionTitle('循环'),
                _repeatRow(c),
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
                  _bpmRow(context),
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
                const _SectionTitle('渐进加速'),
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

  Widget _bpmRow(BuildContext context) {
    final bpm = engine.bpm;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  bpm == null ? 'BPM 未设置' : 'BPM ${bpm.toStringAsFixed(0)}',
                  style: theme.textTheme.titleMedium,
                ),
              ),
              if (bpm != null)
                TextButton(
                  onPressed: () => engine.setBpm(null),
                  child: const Text('清除'),
                ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                onPressed: () => engine.tapTempo(_clock.elapsed),
                child: const Text('跟着音乐敲这里'),
              ),
            ],
          ),
          if (bpm == null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '没有 BPM 时会改用按秒倒计时。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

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
