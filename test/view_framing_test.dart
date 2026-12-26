// FEAT-06 2.3 放大的位置不丢：矩阵和取景互相换算（测试文档 UT-06）。

import 'dart:convert';
import 'dart:math' as math;

import 'package:dance_coach/ui/view_framing.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const _sizes = [
  Size(914, 411),
  Size(411, 914),
  Size(360, 640),
  Size(640, 360),
  Size(411, 320),
];
const _aspects = [16 / 9, 4 / 3, 9 / 16, 1.0];

/// InteractiveViewer 允许的矩阵：放大后视口始终在内容里面。
Matrix4 _matrix(Size viewport, double scale, double u, double v) =>
    Matrix4.diagonal3Values(scale, scale, scale)..setTranslationRaw(
      viewport.width * (1 - scale) * u,
      viewport.height * (1 - scale) * v,
      0,
    );

/// 屏幕中心对着画面（没放大时的视口坐标）的哪一点，不经过被测代码。
Offset _sceneCenter(Matrix4 m, Size viewport) => MatrixUtils.transformPoint(
  Matrix4.inverted(m),
  viewport.center(Offset.zero),
);

void _expectMatrix(Matrix4 actual, Matrix4 expected, {String? reason}) {
  for (var i = 0; i < 16; i++) {
    expect(
      actual.storage[i],
      closeTo(expected.storage[i], 1e-6),
      reason: '$reason 第 $i 个',
    );
  }
}

/// 照着播放页的画面搭一个真的 InteractiveViewer，再按 view_framing.dart 开头的写法接上取景。
class _Host extends StatefulWidget {
  const _Host({
    super.key,
    required this.size,
    required this.aspect,
    this.mirrored = false,
  });

  final Size size;
  final double aspect;
  final bool mirrored;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  final zoom = TransformationController();
  Framing? framing;
  late bool mirrored = widget.mirrored;

  /// 有没有放大，给外面的按钮看。
  final zoomed = ValueNotifier(false);

  Size _viewport = Size.zero;
  bool _applying = false;

  /// 取景或镜像换了，矩阵还没重算。
  bool _stale = false;

  /// 换一次就换一个新的 InteractiveViewer，旧的连惯性一起停掉。
  int _generation = 0;

  /// 点"镜像"按钮。
  void flip() => setState(() {
    mirrored = !mirrored;
    _stale = true;
  });

  /// 点"恢复原始大小"。
  void restore() => setState(() {
    framing = null;
    _stale = true;
  });

  @override
  void initState() {
    super.initState();
    zoom.addListener(() {
      // 正在换矩阵时也会走到这里，"有没有放大"要等这一帧画完再改。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) zoomed.value = framing != null;
      });
      if (_applying || _stale) return;
      framing = framingFromMatrix(
        zoom.value,
        viewport: _viewport,
        aspect: widget.aspect,
        mirrored: mirrored,
      );
    });
  }

  void _apply() {
    _applying = true;
    zoom.value = matrixFromFraming(
      framing,
      viewport: _viewport,
      aspect: widget.aspect,
      mirrored: mirrored,
    );
    _applying = false;
  }

  @override
  void didUpdateWidget(_Host old) {
    super.didUpdateWidget(old);
    if (old.mirrored != widget.mirrored) {
      mirrored = widget.mirrored;
      _stale = true;
    }
  }

  @override
  void dispose() {
    zoom.dispose();
    zoomed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: Stack(
      children: [
        SizedBox.fromSize(
          size: widget.size,
          child: LayoutBuilder(
            builder: (context, c) {
              if (_stale || _viewport != c.biggest) {
                _viewport = c.biggest;
                _stale = false;
                _generation++;
                _apply();
              }
              return InteractiveViewer(
                key: ValueKey(_generation),
                transformationController: zoom,
                minScale: 1,
                maxScale: kMaxViewScale,
                child: Center(
                  child: AspectRatio(
                    aspectRatio: widget.aspect,
                    child: Transform.flip(
                      flipX: mirrored,
                      child: const ColoredBox(
                        key: ValueKey('视频'),
                        color: Color(0xFF123456),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        ValueListenableBuilder(
          valueListenable: zoomed,
          builder: (context, on, _) => on ? const Text('恢复') : const SizedBox(),
        ),
      ],
    ),
  );
}

/// 屏幕中心对着视频的哪里（占宽、高的比例），从渲染树反查，不经过被测代码。
Offset _videoAtCenter(WidgetTester tester, Size viewport) {
  final box = tester.renderObject<RenderBox>(find.byKey(const ValueKey('视频')));
  final p = box.globalToLocal(viewport.center(Offset.zero));
  return Offset(p.dx / box.size.width, p.dy / box.size.height);
}

void main() {
  group('视频在视口里的位置', () {
    test('按比例居中，四周留黑', () {
      final wide = videoRectIn(const Size(914, 411), 16 / 9);
      expect(wide.height, closeTo(411, 1e-9));
      expect(wide.left, closeTo(91.67, 0.01));
      expect(wide.right, closeTo(914 - 91.67, 0.01));
      final tall = videoRectIn(const Size(411, 914), 9 / 16);
      expect(tall.width, closeTo(411, 1e-9));
      expect(tall.top, closeTo(91.67, 0.01));
    });

    test('宽高比还不知道时按 16:9', () {
      final r = videoRectIn(const Size(914, 411), 16 / 9);
      for (final a in [0.0, -1.0, double.nan, double.infinity]) {
        expect(videoRectIn(const Size(914, 411), a), r);
      }
    });
  });

  group('矩阵和取景互相换算', () {
    test('没放大是 null，null 是单位矩阵', () {
      for (final mirrored in [false, true]) {
        expect(
          framingFromMatrix(
            Matrix4.identity(),
            viewport: const Size(411, 914),
            aspect: 9 / 16,
            mirrored: mirrored,
          ),
          isNull,
        );
        expect(
          matrixFromFraming(
            null,
            viewport: const Size(411, 914),
            aspect: 9 / 16,
            mirrored: mirrored,
          ),
          Matrix4.identity(),
        );
      }
    });

    test('只放大了一点点当没有放大', () {
      Framing? at(double scale) => framingFromMatrix(
        _matrix(const Size(914, 411), scale, 0.5, 0.5),
        viewport: const Size(914, 411),
        aspect: 16 / 9,
        mirrored: false,
      );
      expect(at(1.005), isNull);
      expect(at(1.02), isNotNull);
    });

    test('放大 2 倍看左上角', () {
      const viewport = Size(914, 411);
      final f = framingFromMatrix(
        _matrix(viewport, 2, 0, 0),
        viewport: viewport,
        aspect: 16 / 9,
        mirrored: false,
      )!;
      // 屏幕中心对着画面的 (228.5, 102.75)，视频从 91.67 开始、宽 730.67。
      expect(f.cx, closeTo((228.5 - 91.67) / 730.67, 1e-4));
      expect(f.cy, closeTo(0.25, 1e-9));
      expect(f.scale, 2);
    });

    test('随机抽 2000 个：矩阵 → 取景 → 矩阵一致', () {
      final rnd = math.Random(6);
      var checked = 0;
      for (var i = 0; i < 2000; i++) {
        final viewport = _sizes[rnd.nextInt(_sizes.length)];
        final aspect = _aspects[rnd.nextInt(_aspects.length)];
        final mirrored = rnd.nextBool();
        final m = _matrix(
          viewport,
          1.02 + rnd.nextDouble() * 2.98,
          rnd.nextDouble(),
          rnd.nextDouble(),
        );
        final f = framingFromMatrix(
          m,
          viewport: viewport,
          aspect: aspect,
          mirrored: mirrored,
        )!;
        expect(f.cx, inInclusiveRange(0, 1));
        expect(f.cy, inInclusiveRange(0, 1));
        // 屏幕中心在黑边上时会挪到视频边上，不在往返一致的范围里。
        if (!videoRectIn(viewport, aspect).contains(_sceneCenter(m, viewport))) {
          continue;
        }
        checked++;
        _expectMatrix(
          matrixFromFraming(
            f,
            viewport: viewport,
            aspect: aspect,
            mirrored: mirrored,
          ),
          m,
          reason: '$viewport $aspect 镜像 $mirrored $f',
        );
      }
      expect(checked, greaterThan(1000));
    });

    test('随机抽 2000 个：任何取景在任何视口都不越界，没被夹住时中心就是它', () {
      final rnd = math.Random(26);
      for (var i = 0; i < 2000; i++) {
        final viewport = _sizes[rnd.nextInt(_sizes.length)];
        final aspect = _aspects[rnd.nextInt(_aspects.length)];
        final mirrored = rnd.nextBool();
        final f = Framing(
          cx: rnd.nextDouble(),
          cy: rnd.nextDouble(),
          scale: 1.01 + rnd.nextDouble() * 2.99,
        );
        final m = matrixFromFraming(
          f,
          viewport: viewport,
          aspect: aspect,
          mirrored: mirrored,
        );
        final corners = MatrixUtils.inverseTransformRect(
          m,
          Offset.zero & viewport,
        );
        expect(corners.left, greaterThan(-1e-6));
        expect(corners.top, greaterThan(-1e-6));
        expect(corners.right, lessThan(viewport.width + 1e-6));
        expect(corners.bottom, lessThan(viewport.height + 1e-6));

        final video = videoRectIn(viewport, aspect);
        final want = Offset(
          video.left + (mirrored ? 1 - f.cx : f.cx) * video.width,
          video.top + f.cy * video.height,
        );
        final got = _sceneCenter(m, viewport);
        // 中心离内容边缘不到半个窗口时才会被夹住。
        final half = viewport / (2 * f.scale);
        double limit(double v, double h, double size) =>
            v.clamp(h, size - h).toDouble();
        expect(
          got.dx,
          closeTo(limit(want.dx, half.width, viewport.width), 1e-6),
        );
        expect(
          got.dy,
          closeTo(limit(want.dy, half.height, viewport.height), 1e-6),
        );
      }
    });

    test('镜像翻两次还原；翻一次左右对称', () {
      const viewport = Size(914, 411);
      final m = _matrix(viewport, 2.5, 0.2, 0.7);
      Matrix4 flip(Matrix4 from, bool wasMirrored) => matrixFromFraming(
        framingFromMatrix(
          from,
          viewport: viewport,
          aspect: 16 / 9,
          mirrored: wasMirrored,
        ),
        viewport: viewport,
        aspect: 16 / 9,
        mirrored: !wasMirrored,
      );
      final once = flip(m, false);
      _expectMatrix(once, _matrix(viewport, 2.5, 0.8, 0.7));
      _expectMatrix(flip(once, true), m);
    });

    test('横竖屏来回换，用记住的取景算，回到原来的视口还是原来的位置', () {
      const portrait = Size(411, 914);
      const landscape = Size(914, 411);
      // 竖屏里横视频很矮，中心可以很靠近视频上边；到横屏会被夹住。
      const f = Framing(cx: 0.5, cy: 0.05, scale: 2);
      Matrix4 at(Size viewport) => matrixFromFraming(
        f,
        viewport: viewport,
        aspect: 16 / 9,
        mirrored: false,
      );
      expect(at(landscape).storage[13], 0);
      final back = framingFromMatrix(
        at(portrait),
        viewport: portrait,
        aspect: 16 / 9,
        mirrored: false,
      )!;
      expect(back.cy, closeTo(0.05, 1e-9));
    });

    test('屏幕中心在黑边上时取视频的边', () {
      const viewport = Size(411, 914);
      final f = framingFromMatrix(
        _matrix(viewport, 3, 0.5, 0),
        viewport: viewport,
        aspect: 16 / 9,
        mirrored: false,
      )!;
      expect(f.cy, 0);
      expect(f.cx, closeTo(0.5, 1e-9));
    });

    test('视口还没有大小、数值不对时按没有放大处理，不产生 NaN', () {
      final m = _matrix(const Size(914, 411), 2, 0.5, 0.5);
      for (final viewport in [
        Size.zero,
        const Size(400, 0),
        const Size(400, double.infinity),
      ]) {
        expect(
          framingFromMatrix(
            m,
            viewport: viewport,
            aspect: 1,
            mirrored: false,
          ),
          isNull,
        );
        expect(
          matrixFromFraming(
            const Framing(cx: 0.5, cy: 0.5, scale: 2),
            viewport: viewport,
            aspect: 1,
            mirrored: false,
          ),
          Matrix4.identity(),
        );
      }
      expect(
        framingFromMatrix(
          Matrix4.diagonal3Values(double.nan, 1, 1),
          viewport: const Size(400, 300),
          aspect: 1,
          mirrored: false,
        ),
        isNull,
      );
      for (final f in const [
        Framing(cx: double.nan, cy: 0.5, scale: 2),
        Framing(cx: 0.5, cy: double.infinity, scale: 2),
        Framing(cx: 0.5, cy: 0.5, scale: double.nan),
        Framing(cx: 0.5, cy: 0.5, scale: 0.5),
      ]) {
        expect(
          matrixFromFraming(
            f,
            viewport: const Size(400, 300),
            aspect: 1,
            mirrored: false,
          ),
          Matrix4.identity(),
          reason: '$f',
        );
      }
    });

    test('倍数超过上限时按最大倍数', () {
      const viewport = Size(400, 300);
      final f = framingFromMatrix(
        _matrix(viewport, 4.0000001, 0.5, 0.5),
        viewport: viewport,
        aspect: 1,
        mirrored: false,
      )!;
      expect(f.scale, kMaxViewScale);
      expect(Framing.fromJson(f.toJson()), f);
    });
  });

  group('存取', () {
    test('经过 JSON 文本往返一致', () {
      const f = Framing(cx: 0.123456789, cy: 1, scale: 3.3);
      expect(Framing.fromJson(jsonDecode(jsonEncode(f.toJson()))), f);
      // 整数存出来再读回来是 int。
      expect(
        Framing.fromJson(jsonDecode('{"cx":0,"cy":1,"scale":2}')),
        const Framing(cx: 0, cy: 1, scale: 2),
      );
    });

    test('坏数据当没有', () {
      const good = {'cx': 0.5, 'cy': 0.5, 'scale': 2.0};
      expect(Framing.fromJson(good), isNotNull);
      for (final bad in <Object?>[
        null,
        'x',
        1,
        const <Object?>[],
        const <String, Object?>{},
        {'cx': 0.5, 'cy': 0.5},
        {'cx': 0.5, 'scale': 2},
        {...good, 'cx': '0.5'},
        {...good, 'cx': null},
        {...good, 'cx': double.nan},
        {...good, 'cy': double.infinity},
        {...good, 'cy': -0.1},
        {...good, 'cx': 1.1},
        {...good, 'scale': 1},
        {...good, 'scale': 0},
        {...good, 'scale': 4.5},
        {...good, 'scale': double.nan},
      ]) {
        expect(Framing.fromJson(bad), isNull, reason: '$bad');
      }
    });
  });

  group('真的 InteractiveViewer', () {
    const portrait = Size(411, 914);
    const landscape = Size(914, 411);

    Future<_HostState> pump(
      WidgetTester tester,
      Size size, {
      bool mirrored = false,
      double aspect = 16 / 9,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 1000);
      addTearDown(tester.view.reset);
      final key = GlobalKey<_HostState>();
      _hostKey = key;
      await tester.pumpWidget(
        _Host(key: key, size: size, aspect: aspect, mirrored: mirrored),
      );
      return key.currentState!;
    }

    Future<void> change(
      WidgetTester tester,
      Size size, {
      bool mirrored = false,
      double aspect = 16 / 9,
    }) => tester.pumpWidget(
      _Host(key: _hostKey, size: size, aspect: aspect, mirrored: mirrored),
    );

    /// 双指在 [at] 附近张开，放大约 2.4 倍，再拖一段。
    Future<void> pinchAndPan(WidgetTester tester, Offset at, Offset pan) async {
      final a = await tester.startGesture(at - const Offset(30, 0), pointer: 1);
      final b = await tester.startGesture(at + const Offset(30, 0), pointer: 2);
      for (var i = 0; i < 6; i++) {
        await a.moveBy(const Offset(-10, 0));
        await b.moveBy(const Offset(10, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
      await tester.fling(find.byType(InteractiveViewer), pan, 800);
      await tester.pumpAndSettle();
    }

    testWidgets('手势放大后转屏、切镜像、转回来，屏幕中心对着的视频位置不变', (tester) async {
      final host = await pump(tester, landscape);
      await pinchAndPan(tester, const Offset(380, 180), const Offset(60, 20));
      final f = host.framing!;
      expect(f.scale, greaterThan(1.5));

      // 渲染树上量出来的位置和取景一致，惯性滑动停下来的位置也记到了。
      final before = _videoAtCenter(tester, landscape);
      expect(before.dx, closeTo(f.cx, 1e-6));
      expect(before.dy, closeTo(f.cy, 1e-6));

      void same(Offset now) {
        expect(now.dx, closeTo(before.dx, 1e-6));
        expect(now.dy, closeTo(before.dy, 1e-6));
      }

      await change(tester, landscape, mirrored: true);
      same(_videoAtCenter(tester, landscape));
      await change(tester, portrait, mirrored: true);
      same(_videoAtCenter(tester, portrait));
      expect(host.zoom.value.getMaxScaleOnAxis(), closeTo(f.scale, 1e-9));
      await change(tester, portrait);
      same(_videoAtCenter(tester, portrait));
      await change(tester, landscape);
      same(_videoAtCenter(tester, landscape));
      expect(host.framing, f);
    });

    testWidgets('竖视频同样成立', (tester) async {
      final host = await pump(tester, portrait, aspect: 9 / 16);
      await pinchAndPan(tester, const Offset(200, 400), const Offset(-30, 80));
      final f = host.framing!;
      final before = _videoAtCenter(tester, portrait);
      await change(tester, portrait, aspect: 9 / 16, mirrored: true);
      final flipped = _videoAtCenter(tester, portrait);
      expect(flipped.dx, closeTo(before.dx, 1e-6));
      expect(flipped.dy, closeTo(before.dy, 1e-6));
      await change(tester, portrait, aspect: 9 / 16);
      expect(host.framing, f);
    });

    testWidgets('恢复出来的靠边位置，InteractiveViewer 认为合法，再拖也不会跳', (tester) async {
      final host = await pump(tester, landscape);
      // 右下角：两个方向都被夹到头。
      host.framing = const Framing(cx: 1, cy: 1, scale: 3);
      host._apply();
      await tester.pump();
      final corner = host.zoom.value.clone();
      expect(corner.storage[12], closeTo(-914 * 2, 1e-9));
      expect(corner.storage[13], closeTo(-411 * 2, 1e-9));

      // 再往外拖，拖不动；要是矩阵越界，这一下会被拉回去一截。
      await tester.drag(
        find.byType(InteractiveViewer),
        const Offset(-120, -80),
      );
      await tester.pumpAndSettle();
      _expectMatrix(host.zoom.value, corner);

      // 往里拖，正常跟手。
      final g = await tester.startGesture(const Offset(400, 200));
      await g.moveBy(const Offset(30, 0));
      await tester.pump();
      final x0 = host.zoom.value.storage[12];
      await g.moveBy(const Offset(50, 0));
      await tester.pump();
      expect(host.zoom.value.storage[12] - x0, closeTo(50, 1e-6));
      await g.up();
      await tester.pumpAndSettle();
    });

    /// 放大后甩一下，停在惯性还在滑的时候。
    Future<void> flingAndHold(WidgetTester tester) async {
      await pinchAndPan(tester, const Offset(330, 180), const Offset(60, 20));
      await tester.fling(
        find.byType(InteractiveViewer),
        const Offset(-60, 10),
        1200,
      );
      await tester.pump(const Duration(milliseconds: 16));
      final a = _videoAtCenter(tester, landscape);
      await tester.pump(const Duration(milliseconds: 34));
      final b = _videoAtCenter(tester, landscape);
      // 要是已经停了，后面就什么也没测到。
      expect((b - a).distance, greaterThan(0.001));
    }

    testWidgets('甩动后惯性没停就切镜像，看的还是同一处，记住的位置也对', (tester) async {
      final host = await pump(tester, landscape);
      await flingAndHold(tester);
      final before = _videoAtCenter(tester, landscape);
      // 离中线远一点，左右弄反了才看得出来。
      expect((before.dx - 0.5).abs(), greaterThan(0.05));

      host.flip();
      // 惯性的动画比重建先跑，这一帧里它会再写一次旧位置。
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final now = _videoAtCenter(tester, landscape);
        expect(now.dx, closeTo(before.dx, 1e-6), reason: '第 $i 帧');
        expect(now.dy, closeTo(before.dy, 1e-6), reason: '第 $i 帧');
      }
      expect(host.framing!.cx, closeTo(before.dx, 1e-6));
      expect(host.framing!.cy, closeTo(before.dy, 1e-6));
    });

    testWidgets('甩动后惯性没停就恢复原始大小，不会又被写回去', (tester) async {
      final host = await pump(tester, landscape);
      await flingAndHold(tester);
      host.restore();
      await tester.pump(const Duration(milliseconds: 16));
      expect(host.zoom.value, Matrix4.identity());
      await tester.pumpAndSettle();
      expect(host.zoom.value, Matrix4.identity());
      expect(host.framing, isNull);
    });

    testWidgets('外面的按钮跟着"有没有放大"变，在 build 里换矩阵也不报错', (tester) async {
      final host = await pump(tester, landscape);
      expect(find.text('恢复'), findsNothing);
      await pinchAndPan(tester, const Offset(380, 180), const Offset(60, 20));
      expect(find.text('恢复'), findsOneWidget);
      await change(tester, portrait);
      await tester.pumpAndSettle();
      expect(find.text('恢复'), findsOneWidget);
      host.restore();
      await tester.pumpAndSettle();
      expect(find.text('恢复'), findsNothing);
    });

    testWidgets('甩动后惯性没停就转屏，看的还是同一处', (tester) async {
      final host = await pump(tester, landscape);
      await flingAndHold(tester);
      final before = _videoAtCenter(tester, landscape);
      await change(tester, portrait);
      await tester.pumpAndSettle();
      final now = _videoAtCenter(tester, portrait);
      expect(now.dx, closeTo(before.dx, 1e-6));
      expect(now.dy, closeTo(before.dy, 1e-6));
      expect(host.framing!.cx, closeTo(before.dx, 1e-6));
    });
  });
}

late GlobalKey<_HostState> _hostKey;
