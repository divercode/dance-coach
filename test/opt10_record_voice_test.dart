// OPT-10 第二批：录制时报数（需求 2.2，UT-02 ③、UT-03、UT-14）。
//
// 报数用练习页已经载入的那一份 ClickSound（测试里用合成的声音载入一次），假原生端记下每一声
// （`FakeNative.clickPlays`）、载入和释放的次数。"念的时刻"= 发声时刻 + 声音提前量（测试里
// 字的听感起点都是 0）。
import 'dart:typed_data';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/compare/record_page.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/skin/skin_widgets.dart';
import 'package:dance_coach/tick_sound.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_media.dart';

Duration ms(num v) => Duration(microseconds: (v * 1000).round());
Duration sec(num v) => Duration(microseconds: (v * 1e6).round());

const grid = BeatGrid(bpm: 120); // 8、12 秒是"一"
const beats4 = PracticeConfig(
  countdownType: CountdownType.beats,
  countdownBeats: 4,
);

final Map<int, int> _number = {
  for (var n = 1; n <= 8; n++)
    for (final level in ClickLevel.values)
      ClickSound.indexFor(MetronomeSound.voice, n, level): n,
};

/// 报数的声音：十个字都用合成的短音，听感起点都是 0。
Future<VoiceAssets> fakeVoice() async => (
  wavs: [
    for (var i = 0; i < 10; i++)
      Uint8List.fromList(TickSound.beepWav(frequency: 600.0 + 40 * i)),
  ],
  onsetMs: List.filled(10, 0),
);

MetronomeSettings metro({bool on = true, int lead = 0, double music = 1}) =>
    MetronomeSettings(
      enabled: on,
      promptedOutputs: const {'speaker'},
      soundLeadMs: lead,
      musicVolume: music,
    );

/// 练习页那一份已经载入好的声音。
Future<ClickSound> loadedClick(WidgetTester tester) async {
  final click = ClickSound(voiceLoader: fakeVoice);
  click.init();
  for (var i = 0; i < 100 && click.status != ClickStatus.ready; i++) {
    await tester.pump(ms(10));
  }
  expect(click.status, ClickStatus.ready);
  return click;
}

void seedRecordLatency(int playMs) => resetRecordStartLatency(
  StartLatencyModel()
    ..record(AudioOutput.speaker, StartKind.resume, playMs)
    ..record(AudioOutput.speaker, StartKind.resume, playMs),
);

Widget page({
  required ClickSound? click,
  MetronomeSettings? metronome,
  BeatGrid? beatGrid = grid,
  Duration a = const Duration(seconds: 12),
  Duration b = const Duration(seconds: 14),
  int lead = 0,
}) => MaterialApp(
  home: RecordPage(
    videoPath: 'source.mp4',
    a: a,
    b: b,
    speed: 1,
    mirrored: false,
    config: beats4,
    bpm: beatGrid?.bpm,
    grid: beatGrid,
    soundLead: () => lead,
    metronome: metronome,
    click: click,
  ),
);

Future<void> tapStart(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 500; i++) {
    if (find.text('开始').evaluate().isNotEmpty) break;
    await tester.pump(ms(20));
  }
  await tester.tap(find.text('开始'));
  await tester.pump();
}

Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 3000 && !done(); i++) {
    await tester.pump(ms(10));
  }
  expect(done(), isTrue, reason: '30 秒还没到');
}

Future<void> retake(WidgetTester tester) async {
  await tester.tap(find.text('重录').first);
  for (var i = 0; i < 50; i++) {
    await tester.pump(ms(20));
    if (find.text('不要了').evaluate().isNotEmpty) {
      await tester.tap(find.text('不要了'));
      break;
    }
  }
  await tester.pump(sec(1));
}

Future<void> finishUp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(sec(3));
}

/// 等页面准备好（"开始"出来了）。
Future<void> waitReady(WidgetTester tester) async {
  for (var i = 0; i < 500; i++) {
    if (find.text('开始').evaluate().isNotEmpty) return;
    await tester.pump(ms(20));
  }
}

bool voiceSwitch(WidgetTester tester) =>
    tester.widget<Switch>(find.byKey(const ValueKey('record-voice'))).value;

void main() {
  testWidgets('UT-02 ① 报数开：倒计时念"五六七八"，接"一"，不响滴答声', (tester) async {
    final f = installFakes(tester);
    seedRecordLatency(120);
    final click = await loadedClick(tester);
    await tester.pumpWidget(page(click: click, metronome: metro()));
    await tapStart(tester);
    final src = f.video.source!;
    await pumpUntil(tester, () => src.startedAt != null);
    await tester.pump(ms(100));
    final said = [for (final c in f.native.clickPlays) _number[c.sound]];
    expect(said.take(4), [5, 6, 7, 8]);
    expect(fakeTicks, isEmpty);
    await finishUp(tester);
  });

  // 第四批验收"补测试"：报数开着时"八"到第一拍正好一拍，没有用例量过。A = 12 秒在拍子上，
  // 原视频真正走起来的时刻就是第一拍；字的听感起点都是 0，听到的时刻 = 发声时刻 + 提前量。
  for (final lead in [0, 200]) {
    testWidgets('UT-01 报数开、提前量 ${lead}ms："八"到第一拍正好一拍（±30ms）', (tester) async {
      final f = installFakes(tester, walkInSec: 5);
      seedRecordLatency(120);
      final click = await loadedClick(tester);
      await tester.pumpWidget(
        page(
          click: click,
          metronome: metro(lead: lead),
        ),
      );
      await tapStart(tester);
      final src = f.video.source!;
      await pumpUntil(tester, () => src.startedAt != null);
      final eight = f.native.clickPlays[3];
      expect(_number[eight.sound], 8);
      final heard = eight.at.add(ms(lead));
      final gap = src.startedAt!.difference(heard).inMilliseconds;
      expect((gap - 500).abs(), lessThanOrEqualTo(30), reason: '$gap');
      await finishUp(tester);
    });
  }

  testWidgets('UT-01 报数开，走位时连上蓝牙（提前量 0 → 300ms）："八"到第一拍还是一拍', (tester) async {
    final f = installFakes(tester, walkInSec: 5);
    seedRecordLatency(120);
    final click = await loadedClick(tester);
    const settings = MetronomeSettings(
      enabled: true,
      promptedOutputs: {'speaker', 'bluetooth'},
      soundLeadMs: 0,
      outputLeads: {'pool:bluetooth': 300, 'track:bluetooth': 300},
    );
    StartLatencyTracker.instance.setOutput(AudioOutput.speaker);
    addTearDown(
      () => StartLatencyTracker.instance.setOutput(AudioOutput.speaker),
    );
    await tester.pumpWidget(page(click: click, metronome: settings));
    await tapStart(tester);
    await tester.pump(sec(2));
    StartLatencyTracker.instance.setOutput(AudioOutput.bluetooth);
    final src = f.video.source!;
    await pumpUntil(tester, () => src.startedAt != null);
    final eight = f.native.clickPlays[3];
    final heard = eight.at.add(ms(300));
    final gap = src.startedAt!.difference(heard).inMilliseconds;
    expect((gap - 500).abs(), lessThanOrEqualTo(30), reason: '$gap');
    await finishUp(tester);
  });

  testWidgets('UT-02 ③ 有网格、按拍、报数关：滴答声，大数字还是真实拍号', (tester) async {
    final f = installFakes(tester);
    seedRecordLatency(120);
    final click = await loadedClick(tester);
    await tester.pumpWidget(page(click: click, metronome: metro(on: false)));
    await waitReady(tester);
    expect(voiceSwitch(tester), isFalse, reason: '进来时和练习页一样');
    await tapStart(tester);
    final shown = <String>[];
    final src = f.video.source!;
    for (var i = 0; i < 1500 && src.startedAt == null; i++) {
      await tester.pump(ms(10));
      final o = find.byType(CountdownOverlay).evaluate();
      if (o.isEmpty) continue;
      final n = (o.first.widget as CountdownOverlay).number;
      if (n.isNotEmpty && (shown.isEmpty || shown.last != n)) shown.add(n);
    }
    await tester.pump(sec(1));
    expect(shown, ['5', '6', '7', '8']);
    expect(fakeTicks, hasLength(4));
    expect(f.native.clickPlays, isEmpty);
    await finishUp(tester);
  });

  group('UT-03 / AC-2 录制时报数', () {
    for (final lead in [0, 200]) {
      testWidgets('报数开（提前量 $lead）：录制中每一拍都念，拍号对，时刻对（≤ 30ms）', (tester) async {
        final f = installFakes(tester);
        seedRecordLatency(120);
        final click = await loadedClick(tester);
        await tester.pumpWidget(
          page(
            click: click,
            metronome: metro(lead: lead),
            lead: lead,
          ),
        );
        await tapStart(tester);
        final src = f.video.source!;
        await pumpUntil(tester, () => f.native.exports.isNotEmpty);
        final started = src.startedAt!;
        // 录制中：12～14 秒（B 点那一拍不念），"一二三四"。
        final during = [
          for (final c in f.native.clickPlays)
            if (!c.at.add(ms(lead)).isBefore(started.subtract(ms(30))))
              (n: _number[c.sound], at: c.at.add(ms(lead))),
        ];
        // ignore: avoid_print
        print(
          '提前量 $lead：录制中念 ${[for (final d in during) '${d.n}@${d.at.difference(started).inMilliseconds}']}',
        );
        expect([for (final d in during) d.n], [1, 2, 3, 4]);
        for (var i = 0; i < during.length; i++) {
          final want = started.add(ms(500 * i));
          expect(
            during[i].at.difference(want).inMilliseconds.abs(),
            lessThanOrEqualTo(30),
          );
        }
        await finishUp(tester);
      });
    }

    testWidgets('练习页关着、录制页打开：录制中报数；点"重录"还是开着；练习页的设置没变', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      final click = await loadedClick(tester);
      final settings = metro(on: false);
      await tester.pumpWidget(page(click: click, metronome: settings));
      await waitReady(tester);
      expect(voiceSwitch(tester), isFalse);
      await tester.tap(find.byKey(const ValueKey('record-voice')));
      await tester.pump();
      expect(voiceSwitch(tester), isTrue);
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      expect(f.native.clickPlays, isNotEmpty);
      await pumpUntil(tester, () => find.text('重录').evaluate().isNotEmpty);
      await retake(tester);
      await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      expect(voiceSwitch(tester), isTrue, reason: '重录保持刚才的选择');
      expect(settings.enabled, isFalse);
      await finishUp(tester);
    });

    testWidgets('在录制页关掉报数：录制中不报数，录完点"重录"还是关的', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      final click = await loadedClick(tester);
      await tester.pumpWidget(page(click: click, metronome: metro()));
      await waitReady(tester);
      expect(voiceSwitch(tester), isTrue);
      await tester.tap(find.byKey(const ValueKey('record-voice')));
      await tester.pump();
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      expect(f.native.clickPlays, isEmpty);
      await pumpUntil(tester, () => find.text('重录').evaluate().isNotEmpty);
      await retake(tester);
      await pumpUntil(tester, () => find.text('开始').evaluate().isNotEmpty);
      expect(voiceSwitch(tester), isFalse);
      await finishUp(tester);
    });

    testWidgets('没有网格：没有"报数"开关', (tester) async {
      installFakes(tester);
      seedRecordLatency(120);
      final click = await loadedClick(tester);
      await tester.pumpWidget(
        page(click: click, metronome: metro(), beatGrid: null),
      );
      await tester.pump(sec(1));
      expect(find.byKey(const ValueKey('record-voice')), findsNothing);
      await finishUp(tester);
    });

    for (final on in [true, false]) {
      testWidgets('音乐音量 40%、报数${on ? '开' : '关'}：原视频音量 ${on ? 0.4 : 1.0}', (
        tester,
      ) async {
        final f = installFakes(tester);
        seedRecordLatency(120);
        final click = await loadedClick(tester);
        await tester.pumpWidget(
          page(
            click: click,
            metronome: metro(on: on, music: 0.4),
          ),
        );
        await tapStart(tester);
        final src = f.video.source!;
        await pumpUntil(tester, () => src.startedAt != null);
        expect(f.video.volumeOf(src), on ? 0.4 : 1.0);
        await finishUp(tester);
      });
    }
  });

  testWidgets('UT-14 / AC-10 录一条、重录一条、返回：不载入、不释放报数的声音', (tester) async {
    final f = installFakes(tester);
    seedRecordLatency(120);
    final click = await loadedClick(tester);
    final loads = f.native.clickLoads;
    await tester.pumpWidget(page(click: click, metronome: metro()));
    await tapStart(tester);
    await pumpUntil(tester, () => f.native.exports.isNotEmpty);
    await pumpUntil(tester, () => find.text('重录').evaluate().isNotEmpty);
    await retake(tester);
    await tapStart(tester);
    await pumpUntil(tester, () => f.native.exports.length >= 2);
    await finishUp(tester);
    expect(f.native.clickLoads, loads, reason: '不另外载入');
    expect(f.native.clickReleases, 0, reason: '不释放');
    expect(click.status, ClickStatus.ready, reason: '回到练习页马上能响');
  });

  group('第二批验收的小问题（产品经理验收 7d52b8b）', () {
    testWidgets('第 1 条：录完、取消都关掉发声通道；重录时新的一页打开的不被旧的一页关掉', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      final click = await loadedClick(tester);
      await tester.pumpWidget(page(click: click, metronome: metro()));
      await tapStart(tester);
      expect(f.native.clickActives.last, isTrue, reason: '点"开始"时打开');
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      expect(f.native.clickActives.last, isFalse, reason: '录完停在对比页时关掉');
      await pumpUntil(tester, () => find.text('重录').evaluate().isNotEmpty);
      await retake(tester);
      await tapStart(tester);
      final src = f.video.source!;
      await pumpUntil(tester, () => src.startedAt != null);
      await tester.pump(ms(300));
      expect(f.native.clickActives.last, isTrue, reason: '重录的这一条录的时候开着');
      await pumpUntil(tester, () => f.native.exports.length >= 2);
      expect(f.native.clickActives.last, isFalse);
      // 再录一条，数拍时取消：关掉。
      await pumpUntil(tester, () => find.text('重录').evaluate().isNotEmpty);
      await retake(tester);
      // 从这一条开始数（前两条的报数也在 clickPlays 里，原来取消时其实还在"正在打开录像"）。
      final before = f.native.clickPlays.length;
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.clickPlays.length >= before + 2);
      expect(find.text('准备'), findsOneWidget, reason: '真的在数拍');
      expect(f.native.clickActives.last, isTrue);
      await tester.tap(find.text('取消'));
      await tester.pump(sec(1));
      expect(f.native.clickActives.last, isFalse, reason: '取消后关掉');
      await finishUp(tester);
    });

    testWidgets('第 2 条：报数的声音没载入成功：开关变灰，写练习页那句提示，录的时候用滴答声', (tester) async {
      final f = installFakes(tester);
      f.native.clickLoadFails = true;
      seedRecordLatency(120);
      final click = ClickSound(voiceLoader: fakeVoice);
      click.init();
      for (var i = 0; i < 300 && click.status != ClickStatus.failed; i++) {
        await tester.pump(ms(10));
      }
      expect(click.status, ClickStatus.failed);
      await tester.pumpWidget(page(click: click, metronome: metro()));
      await tapStart(tester);
      // 回到可以开始那一页之前先看一眼：在"开始"那一页查。
      await tester.tap(find.text('取消'));
      await tester.pump(sec(1));
      final sw = tester.widget<Switch>(
        find.byKey(const ValueKey('record-voice')),
      );
      expect(sw.onChanged, isNull, reason: '开关变灰');
      expect(sw.value, isFalse);
      expect(find.text(ClickSound.failedMessage), findsOneWidget);
      await tapStart(tester);
      await pumpUntil(tester, () => fakeTicks.length >= 4);
      expect(f.native.clickPlays, isEmpty);
      await finishUp(tester);
    });

    testWidgets('第 3 条：点"报数"两个字也能切换，读屏念"报数"', (tester) async {
      installFakes(tester);
      final click = await loadedClick(tester);
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(page(click: click, metronome: metro()));
      await tester.pump();
      for (var i = 0; i < 500; i++) {
        if (find.text('开始').evaluate().isNotEmpty) break;
        await tester.pump(ms(20));
      }
      Switch sw() =>
          tester.widget<Switch>(find.byKey(const ValueKey('record-voice')));
      expect(sw().value, isTrue);
      expect(
        tester.getSemantics(find.byKey(const ValueKey('record-voice'))),
        isSemantics(label: '报数', hasToggledState: true),
      );
      // 第四批验收第 7 条："不会录进成品"这句留着，读屏不念它（开关的名字还是"报数"）。
      expect(find.text('不会录进成品'), findsOneWidget);
      await tester.tap(find.text('报数'));
      await tester.pump();
      expect(sw().value, isFalse);
      await tester.tap(find.text('报数'));
      await tester.pump();
      expect(sw().value, isTrue);
      semantics.dispose();
      await finishUp(tester);
    });

    testWidgets('第 4 条：声音正好在录的时候才载入好：这一条不报数，下一条才报', (tester) async {
      final f = installFakes(tester);
      seedRecordLatency(120);
      final click = ClickSound(voiceLoader: fakeVoice);
      await tester.pumpWidget(page(click: click, metronome: metro()));
      await tapStart(tester);
      click.init(); // 点完"开始"才载入好
      final src = f.video.source!;
      await pumpUntil(tester, () => src.startedAt != null);
      expect(click.status, ClickStatus.ready);
      await pumpUntil(tester, () => f.native.exports.isNotEmpty);
      expect(f.native.clickPlays, isEmpty, reason: '不会半路开始报数');
      expect(fakeTicks, hasLength(4), reason: '这一条用滴答声数');
      await pumpUntil(tester, () => find.text('重录').evaluate().isNotEmpty);
      await retake(tester);
      await tapStart(tester);
      await pumpUntil(tester, () => f.native.exports.length >= 2);
      expect(f.native.clickPlays, isNotEmpty, reason: '下一条报数');
      await finishUp(tester);
    });
  });
}
