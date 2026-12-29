// FEAT-05：蓝牙下倒计时准时（3.1）、第一次跳回用起播延迟作种子（3.2）、
// 主动建议校准（2.4）、自动校准的流程和对话框（2.1、AC-4、AC-5）。
import 'dart:async';
import 'dart:typed_data';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/beat_widgets.dart';
import 'package:dance_coach/beat/calibrate.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/mic_calibrate.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'feat05_mic_calibrate_test.dart' as f5;
import 'opt03_first_beat_test.dart' as o3;
import 'opt04_calibrate_countdown_test.dart' as o4;

Duration ms(int v) => Duration(milliseconds: v);

/// 报数里最晚的听感起点（界面里是 ClickSound.maxLead）。
Duration get maxOnset => [
  for (var n = 1; n <= 8; n++)
    for (final l in ClickLevel.values) o3.onsetOf(n, l),
].reduce((a, b) => a > b ? a : b);

/// 假的录音：开始、停止各记一下，停止时交出 [recording]。
class FakeMic implements MicPort {
  FakeMic({this.answer = MicPermission.granted, this.recording});

  MicPermission answer;
  MicRecording? recording;
  int asked = 0;
  Duration? startedAt;
  bool recordingNow = false;
  Duration Function()? clock;

  @override
  Future<MicPermission> permission() async {
    asked++;
    return answer;
  }

  @override
  Future<void> start() async {
    recordingNow = true;
    startedAt = clock?.call();
  }

  @override
  Future<MicRecording> stop() async {
    recordingNow = false;
    return recording ?? (pcm: Float32List(0), rate: 44100);
  }
}

/// 按拍倒计时，像界面一样在倒计时一开始把每一下排好（按提前量 + 字的起点提前发声）。
/// 返回每一下"听起来"的时刻相对它该在的时刻差多少毫秒，以及开始倒计时到第一下的等待。
({List<int> offsets, Duration wait, Duration playAt, Duration firstCount})
countdown({required int leadMs, Duration Function()? countdownLead}) {
  late ({
    List<int> offsets,
    Duration wait,
    Duration playAt,
    Duration firstCount,
  })
  out;
  fakeAsync((async) {
    final s = o3.Sim(
      async,
      config: const PracticeConfig(
        countdownType: CountdownType.beats,
        countdownBeats: 4,
      ),
      leadMs: leadMs,
    );
    s.engine.countdownLead = countdownLead;
    final heard = <int>[];
    var due = <Duration>[];
    Duration? begun;
    s.engine.onCountTick = (remaining) {
      if (remaining != s.engine.countdownTotal) return;
      begun = s.now;
      final numbers = s.engine.countdownNumberList;
      due = s.engine.countdownTimes;
      for (var i = 0; i < due.length; i++) {
        final n = numbers[i];
        final level = clickLevelFor(n, AccentMode.oneAndFive, 8);
        final early = ms(leadMs) + o3.onsetOf(n, level);
        final at = due[i];
        final delay = at - early - s.now;
        Timer(delay.isNegative ? Duration.zero : delay, () {
          heard.add((s.now + early - at).inMilliseconds);
        });
      }
    };
    s.engine
      ..setA(o3.sec(8))
      ..setB(o3.sec(12));
    s.engine.togglePlay();
    s.run(ms(20));
    if (countdownLead != null && countdownLead() > Duration.zero) {
      // 还在等：不显示数字。
      expect(s.engine.countdownWaiting, isTrue);
      expect(s.engine.countdownNumber, isNull);
    }
    final playAt = s.engine.countdownPlayAt;
    s.run(o3.sec(3));
    expect(s.engine.phase, PracticePhase.playing);
    out = (
      offsets: heard,
      wait: due.first - begun!,
      playAt: playAt,
      firstCount: due.first,
    );
  });
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('UT-04 / AC-6 蓝牙提前量 300ms：倒计时每一下都准时', () {
    test('先整体等"提前量 + 最晚的字起点"，每一下 ≤ 15ms；视频起播同步后移、节奏不变', () {
      final lead = ms(300) + maxOnset;
      final r = countdown(leadMs: 300, countdownLead: () => lead);
      expect(r.offsets, hasLength(4));
      for (final o in r.offsets) {
        expect(o.abs(), lessThanOrEqualTo(15), reason: '${r.offsets}');
      }
      // 再多留 50ms 余量（OPT-10 第二批验收第 6 条：正好等于提前量时，主线程一忙第一声就晚）。
      expect(
        (r.wait - lead - PracticeEngine.countdownMargin).inMilliseconds.abs(),
        lessThanOrEqualTo(10),
      );
      // 4 拍、120 BPM、A 在拍子上：最后一下之后正好一拍开始播，从第一下算起 2 秒。
      expect(r.playAt - r.firstCount, ms(2000));
    });

    test('对照：不等（原来的做法）时第一下晚了将近 300ms', () {
      final r = countdown(leadMs: 300);
      expect(r.wait, Duration.zero);
      expect(r.offsets.first, greaterThan(250));
    });

    test('等待最多 1 秒', () {
      final r = countdown(leadMs: 300, countdownLead: () => ms(3000));
      expect(r.wait.inMilliseconds, lessThanOrEqualTo(1010));
    });
  });

  group('UT-05 外放提前量 30ms', () {
    test('嗒嗒声（字没有起点）：只等 30ms + 50ms 余量，几乎和原来一样；每一下准时', () {
      final r = countdown(leadMs: 30, countdownLead: () => ms(30));
      expect(r.wait.inMilliseconds, lessThanOrEqualTo(90));
      for (final o in r.offsets) {
        expect(o.abs(), lessThanOrEqualTo(15), reason: '${r.offsets}');
      }
    });

    test('倒计时不由节拍器念（countdownLead 为 0）：不等，和原来一样', () {
      final r = countdown(leadMs: 0, countdownLead: () => Duration.zero);
      expect(r.wait, Duration.zero);
    });
  });

  // BUG-08 2.4 改掉了 FEAT-05 3.2：先跳好再开始以后，起播只剩约 10ms，和跳回差得更远，第一次跳回
  // 不再借用起播的估计，改用"停着跳到这一段起点用的时间"。
  group('UT-06 / AC-7 第一次跳回（BUG-08 2.4 改过）', () {
    const sp = AudioOutput.speaker;
    const bt = AudioOutput.bluetooth;

    test('跳回没有样本、起播有样本（180ms）：不借用起播的，用默认 100ms', () {
      final m = StartLatencyModel()..record(bt, StartKind.resume, 180);
      expect(m.estimateMs(bt, StartKind.seek), StartLatencyModel.defaultMs);
      expect(m.count(bt, StartKind.seek), 0);
    });

    // BUG-09 2.3：停着量的只到"跳好"，跳好以后还要一会儿才出声，加上起播的估计。
    test('这一段停着跳到起点量过（210ms）：第一次跳回用它 + 起播的估计；有了真正的跳回样本就用自己的', () {
      const seg = 'v#32';
      final m = StartLatencyModel()..recordProbe(bt, 210, segment: seg);
      expect(
        m.estimateMs(bt, StartKind.seek, segment: seg),
        210 + StartLatencyModel.defaultMs,
        reason: '起播还没有样本：加默认值',
      );
      m.record(bt, StartKind.resume, 64);
      expect(m.estimateMs(bt, StartKind.seek, segment: seg), 274);
      m.record(sp, StartKind.resume, 10);
      expect(
        m.estimateMs(bt, StartKind.seek, segment: seg),
        274,
        reason: '只加同一输出方式的起播',
      );
      expect(
        m.estimateMs(bt, StartKind.seek, segment: 'v#80'),
        StartLatencyModel.defaultMs,
        reason: '别的段不用它',
      );
      m.record(bt, StartKind.seek, 190, segment: seg);
      expect(m.estimateMs(bt, StartKind.seek, segment: seg), 190);
    });

    test('两者都没有：100ms；只看同一输出方式的起播', () {
      final m = StartLatencyModel()..record(sp, StartKind.resume, 60);
      expect(m.estimateMs(bt, StartKind.seek), StartLatencyModel.defaultMs);
      expect(StartLatencyModel().estimateMs(sp, StartKind.seek), 100);
    });

    test('有跳回样本后用自己的', () {
      final m = StartLatencyModel()
        ..record(bt, StartKind.resume, 180)
        ..record(bt, StartKind.seek, 40);
      expect(m.estimateMs(bt, StartKind.seek), 40);
    });

    test('起播不受跳回影响（没有起播样本时还是 100）', () {
      final m = StartLatencyModel()..record(bt, StartKind.seek, 40);
      expect(m.estimateMs(bt, StartKind.resume), 100);
    });

    test('引擎第一次跳回的提前量不借用起播的估计值', () {
      fakeAsync((async) {
        final s = o3.Sim(async);
        final t = StartLatencyTracker()..output = bt;
        t.model.record(bt, StartKind.resume, 180);
        s.engine.startLatency = t.estimate;
        s.engine
          ..setA(o3.sec(8))
          ..setB(o3.sec(10));
        s.engine.togglePlay();
        s.run(o3.sec(1));
        expect(s.engine.jumpLead, ms(StartLatencyModel.defaultMs));
      });
    });
  });

  group('2.4 主动建议校准', () {
    test('三种输出方式都要校准过才不提示；外放旧数据调过（不是 0）也算校准过', () {
      const s = MetronomeSettings();
      for (final o in AudioOutput.all) {
        expect(s.isCalibrated('pool', o), isFalse, reason: o);
      }
      expect(
        const MetronomeSettings(soundLeadMs: 40)
            .isCalibrated('pool', 'speaker'),
        isTrue,
      );
      expect(
        const MetronomeSettings(soundLeadCompatMs: 0)
            .isCalibrated('track', 'speaker'),
        isFalse,
      );
      // 校准（自动、听两声对齐、±10）写进去以后就算，哪怕值是 0。
      final c = s.withLeadFor('pool', 0, output: AudioOutput.speaker);
      expect(c.isCalibrated('pool', AudioOutput.speaker), isTrue);
      expect(c.isCalibrated('track', AudioOutput.speaker), isFalse);
      final w = s.withLeadFor('track', 60, output: AudioOutput.wired);
      expect(w.isCalibrated('track', AudioOutput.wired), isTrue);
      // OPT-07 时单独记过的有线 / 蓝牙值也算。
      expect(
        const MetronomeSettings(outputLeads: {'pool:bluetooth': 250})
            .isCalibrated('pool', AudioOutput.bluetooth),
        isTrue,
      );
    });

    test('每种输出方式只提示一次，存下来读回来一样', () {
      final s = const MetronomeSettings()
          .copyWith(promptedOutputs: {AudioOutput.speaker})
          .withLeadFor('pool', 35, output: AudioOutput.wired);
      final back = MetronomeSettings.fromJson(s.toJson());
      expect(back.promptedOutputs, {AudioOutput.speaker});
      expect(back.btPromptShown, isFalse);
      expect(back.calibrated, {'pool:wired'});
    });
  });

  group('自动校准的流程（假时钟）', () {
    test('先静音录音、再放"嗒"：排在每拍之后 200ms 减当前提前量，满音量、嗒嗒声；不改滑块', () {
      fakeAsync((async) {
        Duration now() => async.elapsed;
        final ref = o4.FakeReference(now);
        final fired = <(Duration, double)>[];
        final driver = MetronomeDriver(
          (level, volume, n) => fired.add((now(), volume)),
        );
        final mic = FakeMic(
          recording: (pcm: f5.synth(lateMs: 40), rate: f5.rate),
        )..clock = now;
        final s = CalibrationSession(
          reference: ref,
          driver: driver,
          settings: () => const MetronomeSettings(volume: 0.3),
          clock: now,
          leadMs: 50,
        );
        s.start();
        async.flushMicrotasks();
        for (var i = 0; i < 100; i++) {
          async.elapse(ms(10));
          s.frame();
        }
        fired.clear();
        MicResult? result;
        var done = false;
        s.runAuto(mic).then((r) {
          result = r;
          done = true;
        });
        expect(s.autoRunning, isTrue);
        while (!done) {
          async.elapse(ms(10));
          s.frame();
          expect(fired.every((f) => f.$1 >= mic.startedAt!), isTrue);
        }
        expect(mic.recordingNow, isFalse);
        expect(s.autoRunning, isFalse);
        expect(s.leadMs, 50);
        expect(result!.ok, isTrue, reason: '$result');
        expect(micLeadMs(50, result!), closeTo(90, 5));
        // 16 下左右，满音量，都在"拍子 + 200 − 50"上（假播放器从 0 开始，拍子在 300 + 600k）。
        expect(fired.length, inInclusiveRange(kMicClicks - 1, kMicClicks + 1));
        for (final (t, v) in fired) {
          expect(v, 1.0);
          final rel = t.inMilliseconds - 300 - 150;
          expect(rel % 600 <= 12 || rel % 600 >= 588, isTrue, reason: '$t');
        }
        s.stop();
        async.flushMicrotasks();
      });
    });

    test('中途停了（关掉对话框）：返回 null，录音也停', () {
      fakeAsync((async) {
        Duration now() => async.elapsed;
        final mic = FakeMic()..clock = now;
        final s = CalibrationSession(
          reference: o4.FakeReference(now),
          driver: MetronomeDriver((_, _, _) {}),
          settings: () => const MetronomeSettings(),
          clock: now,
          leadMs: 0,
        );
        s.start();
        async.flushMicrotasks();
        Object? result = 'pending';
        s.runAuto(mic).then((r) => result = r);
        async.elapse(ms(2000));
        s.stop();
        async.elapse(o3.sec(10));
        expect(result, isNull);
        expect(mic.recordingNow, isFalse);
      });
    });
  });

  group('校准对话框（AC-4、AC-5）', () {
    const channel = MethodChannel('dance_coach/test_click_feat05');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Future<(BeatController, ClickSound)> open(
      WidgetTester tester,
      FakeMic mic, {
      StartLatencyTracker? latency,
    }) async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'clickLoad') return {'ok': true, 'engine': 'pool'};
        return true;
      });
      final click = ClickSound(channel: channel);
      addTearDown(click.dispose);
      await tester.runAsync(click.init);
      final beat = BeatController()
        ..updateSettings(const MetronomeSettings(soundLeadMs: 20));
      addTearDown(beat.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CalibrateDialog(
                beat: beat,
                click: click,
                reference: o4.FakeReference(() => Duration.zero),
                latency: latency ?? StartLatencyTracker(channel: channel),
                mic: mic,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return (beat, click);
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('拒绝录音权限：说明原因，"听两声对齐"照常可用', (tester) async {
      final mic = FakeMic(answer: MicPermission.denied);
      final (beat, _) = await open(tester, mic);
      await tester.tap(find.byKey(const ValueKey('micCalibrate')));
      await tester.pump();
      expect(find.textContaining('没有录音权限'), findsOneWidget);
      expect(mic.startedAt, isNull);
      await tester.tap(find.byTooltip('提前 5 毫秒'));
      await tester.pump();
      expect(find.text('+25 毫秒'), findsOneWidget);
      await tester.tap(find.text('用这个值'));
      await tester.pump();
      expect(beat.settings.leadMsFor('pool'), 25);
      await close(tester);
    });

    testWidgets('选了"不再询问"：提示去系统设置', (tester) async {
      final (_, _) = await open(tester, FakeMic(answer: MicPermission.blocked));
      await tester.tap(find.byKey(const ValueKey('micCalibrate')));
      await tester.pump();
      expect(find.textContaining('系统设置'), findsOneWidget);
      await close(tester);
    });

    testWidgets('测出来：放到滑块上（还没保存），点"用这个值"才写进去；量的时候用嗒嗒声，量完换回报数', (tester) async {
      final mic = FakeMic(
        recording: (pcm: f5.synth(lateMs: 60), rate: f5.rate),
      );
      final (beat, click) = await open(tester, mic);
      expect(click.sound, MetronomeSound.voice);
      await tester.tap(find.byKey(const ValueKey('micCalibrate')));
      await tester.pump();
      expect(mic.recordingNow, isTrue);
      expect(click.sound, MetronomeSound.click);
      expect(find.text('用这个值'), findsOneWidget);
      await tester.runAsync(() async {}); // 让分析跑完
      await tester.pump(kMicRecordFor + const Duration(milliseconds: 100));
      await tester.pump();
      expect(click.sound, MetronomeSound.voice);
      // 20 + 60 = 80（测量误差几毫秒，对齐到 5ms 还是 80）。
      final shown = find.byKey(const ValueKey('micResult'));
      expect(
        shown.evaluate().isEmpty ? null : (tester.widget(shown) as Text).data,
        contains('测得提前 +80 毫秒'),
      );
      expect(find.text('+80 毫秒'), findsOneWidget);
      expect(beat.settings.leadMsFor('pool'), 20);
      await tester.tap(find.text('用这个值'));
      await tester.pump();
      expect(beat.settings.leadMsFor('pool'), 80);
      expect(beat.settings.isCalibrated('pool', AudioOutput.speaker), isTrue);
      await close(tester);
    });

    testWidgets('校准中途输出设备变了：这次结果作废，提示重试，不改滑块（X2）', (tester) async {
      final mic = FakeMic(
        recording: (pcm: f5.synth(lateMs: 60), rate: f5.rate),
      );
      final latency = StartLatencyTracker(channel: channel);
      final (beat, _) = await open(tester, mic, latency: latency);
      await tester.tap(find.byKey(const ValueKey('micCalibrate')));
      await tester.pump();
      latency.output = 'bluetooth:Buds'; // 录音时连上了蓝牙
      await tester.runAsync(() async {});
      await tester.pump(kMicRecordFor + const Duration(milliseconds: 100));
      await tester.pump();
      expect(find.textContaining('这次结果作废'), findsOneWidget);
      expect(find.text('+20 毫秒'), findsOneWidget);
      expect(beat.settings.leadMsFor('pool'), 20);
      await close(tester);
    });

    testWidgets('太吵（偏差忽大忽小）：提示再试或用"听两声对齐"，不改滑块', (tester) async {
      final mic = FakeMic(
        recording: (pcm: f5.synth(lateMs: 62, jitterMs: 40), rate: f5.rate),
      );
      final (beat, _) = await open(tester, mic);
      await tester.tap(find.byKey(const ValueKey('micCalibrate')));
      await tester.pump();
      await tester.pump(kMicRecordFor + const Duration(milliseconds: 100));
      await tester.pump();
      expect(find.textContaining('环境太吵或声音太小'), findsOneWidget);
      expect(find.text('+20 毫秒'), findsOneWidget);
      expect(beat.settings.leadMsFor('pool'), 20);
      await close(tester);
    });
  });
}
