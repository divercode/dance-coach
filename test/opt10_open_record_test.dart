// OPT-10：从练习页点"录制对比"进录制页，传进去的东西对不对（验收第一批修改的第 6 条）。
//
// 第二批又往这一处加了参数，漏传一个不会报错，所以单独查：A、B、速度、网格、节拍器、报数的声音，
// 声音提前量取标准方式（pool）那一份，进来以后换了输出拿到的是新的。
import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/feat07_play.dart';

void main() {
  testWidgets('从练习页点"录制对比"：A、B、网格、节拍器、声音都传进去；提前量是标准的、现取的', (tester) async {
    final p = await open(
      tester,
      a: 8,
      b: 12,
      metronome: const MetronomeSettings(
        enabled: true,
        promptedOutputs: {'speaker', 'bluetooth'},
        soundLeadMs: 80, // 标准方式（SoundPool）
        soundLeadCompatMs: 150, // 兼容方式（AudioTrack）
        compatSound: true,
        outputLeads: {'pool:bluetooth': 300, 'track:bluetooth': 350},
      ),
    );
    await p.advance(const Duration(milliseconds: 500));
    final engine = p.engine; // 录制页盖上以后就找不到练习页的引擎了
    await p.tapTooltip('录制对比');
    await p.advance(const Duration(milliseconds: 500));
    final page = tester.widget<RecordPage>(find.byType(RecordPage));
    expect(page.a, sec(8));
    expect(page.b, sec(12));
    expect(page.speed, engine.currentSpeed);
    expect(page.grid, isNotNull);
    expect(page.bpm, 120);
    expect(page.metronome?.enabled, isTrue);
    expect(page.click, isNotNull);
    expect(page.config.countdownType, engine.config.countdownType);
    // 滴答声一直走标准方式：开着"兼容发声"也取标准的那一份。
    expect(page.soundLead!(), 80);
    // 进来以后才连上蓝牙：点"开始"时现取，拿到的是新的。
    useBluetooth(p);
    expect(page.soundLead!(), 300);
    // 练习停下了。
    expect(engine.phase, isNot(PracticePhase.playing));
    StartLatencyTracker.instance.setOutput(AudioOutput.speaker);
    await tester.pumpWidget(const SizedBox());
    await p.advance(const Duration(seconds: 2));
  });

  testWidgets('A、B 不到 1 秒点"录制对比"：提示太短，练习不停（修改的第 1 条）', (tester) async {
    final p = await open(tester, a: 8, b: 8.5, metronome: ticking);
    await pressPlay(p);
    await p.advance(const Duration(seconds: 2));
    expect(p.engine.phase, PracticePhase.playing);
    await p.tapTooltip('录制对比');
    await p.advance(const Duration(milliseconds: 300));
    expect(find.byType(RecordPage), findsNothing);
    expect(find.textContaining('太短'), findsOneWidget);
    expect(p.engine.phase, PracticePhase.playing, reason: '练习不跟着停');
    await tester.pumpWidget(const SizedBox());
    await p.advance(const Duration(seconds: 2));
  });
}
