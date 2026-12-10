import 'dart:typed_data';

import 'package:dance_coach/beat/beat_grid.dart';
import 'package:dance_coach/beat/beat_widgets.dart';
import 'package:dance_coach/beat/calibrate.dart';
import 'package:dance_coach/beat/eights.dart';
import 'package:dance_coach/beat/metronome.dart';
import 'package:dance_coach/beat/start_latency.dart';
import 'package:dance_coach/models.dart';
import 'package:dance_coach/practice_engine.dart';
import 'package:fake_async/fake_async.dart';
import 'package:material_ui/material_ui.dart';

import 'opt03_first_beat_test.dart' as o3;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// OPT-04：倒计时念的数接上起播后的第一拍；校准改成"听两声对齐"。

Duration ms(int v) => Duration(milliseconds: v);

/// 假的参考声播放器：按假时钟往前走，每遍 [kReferenceLength] 后回到 0。
class FakeReference implements ReferencePort {
  FakeReference(this.clock);

  final Duration Function() clock;
  Duration? _startedAt;
  bool stopped = false;

  /// 播放器报告位置比真实位置晚多少（模拟查询的抖动）。
  Duration lag = Duration.zero;

  @override
  Future<void> start() async => _startedAt = clock();

  @override
  Future<Duration> position() async {
    final t = clock() - _startedAt! - lag;
    final us = t.inMicroseconds % kReferenceLength.inMicroseconds;
    return Duration(microseconds: us < 0 ? 0 : us);
  }

  @override
  Future<void> stop() async => stopped = true;

  double volume = 1;

  @override
  Future<void> setVolume(double v) async => volume = v;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('UT-01 倒计时念的数', () {
    const grid = BeatGrid(bpm: 120); // 0 秒是"一"，一拍 0.5 秒

    test('A 在任意拍号上，4 拍和 8 拍都念它前面那几拍的真实拍号', () {
      for (var n = 1; n <= 8; n++) {
        final a = grid.beatTime(8 + n - 1); // 第二个八拍的第 n 拍
        final four = countdownNumbersBefore(grid, a, 4);
        final eight = countdownNumbersBefore(grid, a, 8);
        expect(four, [for (var k = 4; k >= 1; k--) (n - k - 1) % 8 + 1]);
        expect(eight, [for (var k = 8; k >= 1; k--) (n - k - 1) % 8 + 1]);
      }
      // 需求里的例子
      expect(countdownNumbersBefore(grid, grid.beatTime(10), 4), [7, 8, 1, 2]);
      expect(countdownNumbersBefore(grid, grid.beatTime(12), 8), [
        5,
        6,
        7,
        8,
        1,
        2,
        3,
        4,
      ]);
    });

    test('起点不在拍子上：接它之后的第一拍', () {
      // 4.6 秒在"二"（4.5）和"三"（5.0）之间，第一拍是"三"。
      expect(countdownNumbersBefore(grid, ms(4600), 4), [7, 8, 1, 2]);
      // 差 1ms 以内算在拍子上。
      expect(countdownNumbersBefore(grid, ms(4501), 4), [6, 7, 8, 1]);
    });

    test('在网格起点之前也能往前数；4 拍一组的网格念 1～4', () {
      expect(countdownNumbersBefore(grid, Duration.zero, 4), [5, 6, 7, 8]);
      const four = BeatGrid(bpm: 120, beatsPerBar: 4);
      expect(countdownNumbersBefore(four, ms(1000), 4), [3, 4, 1, 2]);
    });
  });

  group('参考声', () {
    test('19.2 秒、22050Hz，每拍一下"咚"，起音落在网格的拍子上', () {
      final wav = referenceWav();
      final d = ByteData.sublistView(wav);
      expect(d.getUint32(24, Endian.little), kReferenceRate);
      final n = (wav.length - 44) ~/ 2;
      expect(n, kReferenceRate * 19200 ~/ 1000);
      double at(int i) => d.getInt16(44 + i * 2, Endian.little) / 32768;
      for (var k = 0; k < kReferenceBeats; k++) {
        final beat = referenceGrid.beatTime(k);
        final i = kReferenceRate * beat.inMicroseconds ~/ 1000000;
        // 拍子前 5ms 是静的，拍子后 2ms 内已经响起来。
        var before = 0.0, after = 0.0;
        for (var j = i - 110; j < i; j++) {
          before = before > at(j).abs() ? before : at(j).abs();
        }
        for (var j = i; j < i + 44; j++) {
          after = after > at(j).abs() ? after : at(j).abs();
        }
        expect(before, lessThan(0.01), reason: '第 $k 拍之前');
        expect(after, greaterThan(0.2), reason: '第 $k 拍');
      }
    });

    test('滑块值对齐到 5ms，限制在 ±200ms', () {
      expect(snapCalibrateMs(42), 40);
      expect(snapCalibrateMs(43), 45);
      expect(snapCalibrateMs(-260), -200);
      expect(snapCalibrateMs(999), 200);
    });
  });

  group('UT-03 校准时节拍器跟着参考声的拍子', () {
    /// 跑 [run]，返回每一声"听起来"的时刻（发声 + 字的起点 + 提前量）相对最近一拍参考声差多少。
    List<int> session({
      required int leadMs,
      Duration run = const Duration(seconds: 25),
      Duration lag = Duration.zero,
      Duration Function(int, ClickLevel)? onset,
      void Function(CalibrationSession, Duration)? during,
    }) {
      final fired = <Duration>[];
      late List<int> out;
      fakeAsync((async) {
        Duration now() => async.elapsed;
        final ref = FakeReference(now)..lag = lag;
        var currentLead = leadMs;
        final driver = MetronomeDriver(
          (level, _, n) => fired.add(
            now() + (onset?.call(n, level) ?? Duration.zero) + ms(currentLead),
          ),
          soundLead: onset,
        );
        final s = CalibrationSession(
          reference: ref,
          driver: driver,
          settings: () => const MetronomeSettings(),
          clock: now,
          leadMs: leadMs,
        );
        s.start();
        async.flushMicrotasks();
        final end = now() + run;
        while (now() < end) {
          async.elapse(ms(10));
          s.frame();
          during?.call(s, now());
          currentLead = s.leadMs;
        }
        s.stop();
        async.flushMicrotasks();
        expect(ref.stopped, isTrue);
        // 参考声的拍子在开始播放后 300 + 600k 毫秒（假播放器从 0 开始放）。
        out = [
          for (final f in fired)
            () {
              final rel = f.inMicroseconds - kReferenceFirstBeat.inMicroseconds;
              final p = kReferencePeriod.inMicroseconds;
              final k = (rel / p).round();
              return ((rel - k * p) / 1000).round();
            }(),
        ];
      });
      return out;
    }

    test('提前量是多少，节拍器就提前多少；听起来和参考声对齐', () {
      for (final lead in [0, 40, 120]) {
        final off = session(leadMs: lead);
        // 25 秒里约 41 拍，跨过一次循环接缝，不丢、不重复。
        expect(off.length, inInclusiveRange(40, 42), reason: 'lead $lead');
        for (final o in off) {
          expect(o.abs(), lessThanOrEqualTo(2), reason: 'lead $lead');
        }
      }
    });

    test('报数时也减去每个字的听感起点', () {
      final off = session(
        leadMs: 30,
        onset: (n, _) => ms(n * 10),
        run: const Duration(seconds: 6),
      );
      expect(off, isNotEmpty);
      for (final o in off) {
        expect(o.abs(), lessThanOrEqualTo(2));
      }
    });

    test('拖滑块马上生效：下一拍就按新值', () {
      final fired = <Duration>[];
      fakeAsync((async) {
        Duration now() => async.elapsed;
        final driver = MetronomeDriver((_, _, _) => fired.add(now()));
        final s = CalibrationSession(
          reference: FakeReference(now),
          driver: driver,
          settings: () => const MetronomeSettings(),
          clock: now,
          leadMs: 0,
        );
        s.start();
        async.flushMicrotasks();
        while (now() < const Duration(seconds: 3)) {
          async.elapse(ms(10));
          s.frame();
        }
        s.leadMs = 100; // 3 秒时拖到 +100
        while (now() < const Duration(seconds: 6)) {
          async.elapse(ms(10));
          s.frame();
        }
        s.stop();
      });
      int offset(Duration t) {
        final rel = t.inMicroseconds - kReferenceFirstBeat.inMicroseconds;
        final p = kReferencePeriod.inMicroseconds;
        return ((rel - (rel / p).round() * p) / 1000).round();
      }

      final before = fired.where((t) => t < ms(2900)).map(offset);
      final after = fired.where((t) => t > ms(3700)).map(offset);
      expect(before, everyElement(inInclusiveRange(-2, 2)));
      expect(after, everyElement(inInclusiveRange(-102, -98)));
    });

    test('播放器报告的位置有抖动时（晚 30ms）也不会重复或丢拍', () {
      final off = session(leadMs: 0, lag: ms(30));
      expect(off.length, inInclusiveRange(40, 42));
    });
  });

  group('3.5 起播、跳转后不抢拍、不重复', () {
    /// 每一拍听到的时刻相对视频播到它差多少；每遍开头那一拍单独返回。
    ({List<int> rest, List<int> firsts, int heard, String heardList}) loop(
      FakeAsync async, {
      required Duration latency,
      Duration stale = Duration.zero,
    }) {
      final s = o3.Sim(
        async,
        config: const PracticeConfig(
          countdownType: CountdownType.off,
          repeatCount: 3,
        ),
      );
      s.player
        ..latency = latency
        ..staleFor = stale;
      s.engine
        ..setA(const Duration(seconds: 8))
        ..setB(const Duration(seconds: 12));
      s.engine.togglePlay();
      s.run(const Duration(seconds: 14));
      expect(s.engine.phase, PracticePhase.finished);
      final offs = s.offsets();
      final rest = <int>[];
      final firsts = <int>[];
      for (var i = 0; i < offs.length; i++) {
        // 每遍 8 拍：第 0、8、16 个是开头的"一"
        (i % 8 == 0 ? firsts : rest).add(offs[i].$2);
      }
      return (
        rest: rest,
        firsts: firsts,
        heard: s.heard.length,
        heardList: [for (final h in s.heard) "${h.$1.inMilliseconds}:${h.$2}"]
            .join(" "),
      );
    }

    for (final (latency, stale) in [(80, 0), (120, 100), (40, 60)]) {
      test('起播延迟 ${latency}ms、跳转后旧位置 ${stale}ms：每拍只念一次，开头以外的拍子不抢拍', () {
        fakeAsync((async) {
          final r = loop(async, latency: ms(latency), stale: ms(stale));
          expect(r.heard, 3 * 8 + 1, reason: r.heardList);
          for (final o in r.rest) {
            expect(o.abs(), lessThanOrEqualTo(15), reason: '$r');
          }
          // 开头那一拍是提前安排的，按"视频马上开始"排，起播延迟多少就早多少（已知限制）。
          for (final o in r.firsts) {
            expect(o, inInclusiveRange(-latency - 15, 15), reason: '$r');
          }
        });
      });
    }

    test('驱动：位置被校正往回退了 200ms（当成跳转），刚念过的那一拍不再念', () {
      final fired = <int>[];
      fakeAsync((async) {
        final d = MetronomeDriver((_, _, n) => fired.add(n));
        const grid = BeatGrid(bpm: 120);
        const settings = MetronomeSettings(enabled: true);
        var pos = ms(3800);
        void frame() => d.onFrame(
          grid: grid,
          settings: settings,
          position: pos,
          speed: 1.0,
          playing: true,
          wall: async.elapsed,
        );
        while (pos < ms(4100)) {
          frame();
          async.elapse(ms(10));
          pos += ms(10);
        }
        expect(fired, [1]); // 4 秒的"一"
        pos -= ms(200); // 校正：真实位置其实在 3.9 秒
        while (pos < ms(4400)) {
          frame();
          async.elapse(ms(10));
          pos += ms(10);
        }
        expect(fired, [1]);
        while (pos < ms(4600)) {
          frame();
          async.elapse(ms(10));
          pos += ms(10);
        }
        expect(fired, [1, 2]);
      });
    });
  });

  group('UT-02 校准对话框', () {
    const channel = MethodChannel('dance_coach/test_click_opt04');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    testWidgets('拖到 +15ms 点"用这个值"：写进当前发声方式（兼容方式）的提前量，标准方式不变', (tester) async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'clickLoad') {
          return {'ok': true, 'engine': 'track'};
        }
        return true;
      });
      final click = ClickSound(channel: channel);
      addTearDown(click.dispose);
      await tester.runAsync(click.init);
      expect(click.engine, 'track');
      final beat = BeatController()
        ..updateSettings(
          const MetronomeSettings(soundLeadMs: 50, soundLeadCompatMs: 80),
        );
      addTearDown(beat.dispose);
      final ref = _InstantReference();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            // 不用全 App 共用的 StartLatencyTracker.instance（它走真的原生通道、带着别的测试留下的
            // 监听），每个测试自己一个。
            body: CalibrateDialog(
              beat: beat,
              click: click,
              reference: ref,
              latency: StartLatencyTracker(channel: channel),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('+80 毫秒'), findsOneWidget);
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byTooltip('提前 5 毫秒'));
        await tester.pump();
      }
      expect(find.text('+95 毫秒'), findsOneWidget);
      await tester.tap(find.text('用这个值'));
      await tester.pump();
      expect(beat.settings.leadMsFor('track'), 95);
      expect(beat.settings.leadMsFor('pool'), 50);
      await tester.pumpWidget(const SizedBox());
      expect(ref.stopped, isTrue);
    });
  });
}

class _InstantReference implements ReferencePort {
  bool stopped = false;

  @override
  Future<void> start() async {}

  @override
  Future<Duration> position() async => Duration.zero;

  @override
  Future<void> stop() async => stopped = true;

  double volume = 1;

  @override
  Future<void> setVolume(double v) async => volume = v;
}
