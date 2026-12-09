// 界面皮肤：默认是最早的经典深色界面，另有三套二次元风格，用户在设置里自己选。
//
//  经典 classic —— 最早的样子：近黑底、青绿主色，系统字体。
//  舞台 stage —— 偶像打歌现场：夜空紫底、应援棒粉 + 青，霓虹发光。
//  漫画 manga —— 少女漫画分镜：纸白底、粗墨线描边、错位硬阴影、网点。
//  糖果 candy —— 软萌糖果：奶油底、草莓粉 + 薰衣草紫，大圆角、柔光阴影。

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum SkinId { classic, stage, manga, candy }

/// 经典界面的 A 点、B 点颜色（也是它的主题种子色）。
const Color kClassicA = Color(0xFF2DD4BF);
const Color kClassicB = Color(0xFFFBBF24);

const String kFontKuaiLe = 'ZcoolKuaiLe';
const String kFontHuangYou = 'ZcoolHuangYou';

/// 糖果皮肤的西文、数字用系统字体（快乐体的 0 像 D、B 像小旗）。
const String kFontCandyLatin = 'Roboto';

class Skin {
  const Skin({
    required this.id,
    required this.name,
    required this.tagline,
    required this.brightness,
    required this.background,
    required this.backgroundAlt,
    required this.surface,
    required this.surfaceHigh,
    required this.ink,
    required this.muted,
    required this.primary,
    required this.onPrimary,
    required this.secondary,
    required this.colorA,
    required this.colorB,
    required this.videoBackground,
    required this.displayFont,
    this.displayFallback,
    required this.radius,
    required this.outline,
    required this.outlineWidth,
    required this.hardShadow,
    required this.glow,
    required this.countdownCaption,
    required this.restCaption,
  });

  final SkinId id;

  /// 在风格选择器里显示的名字和一句话说明。
  final String name;
  final String tagline;

  final Brightness brightness;
  final Color background;

  /// 背景上的第二种颜色（渐变、网点等）。
  final Color backgroundAlt;
  final Color surface;
  final Color surfaceHigh;

  /// 主要文字颜色；漫画皮肤里也是描边颜色。
  final Color ink;
  final Color muted;
  final Color primary;
  final Color onPrimary;
  final Color secondary;

  /// A 点、B 点的颜色。
  final Color colorA;
  final Color colorB;

  /// 视频画面四周留黑的颜色。
  final Color videoBackground;

  /// 标题、按钮文字、大数字用的字体。
  final String? displayFont;

  /// displayFont 缺字时依次尝试的字体（糖果皮肤用它让中文走快乐体、西文数字走系统圆体）。
  final List<String>? displayFallback;
  final double radius;

  /// 面板、按钮的描边。
  final Color outline;
  final double outlineWidth;

  /// 漫画风的错位硬阴影（不模糊）。
  final bool hardShadow;

  /// 舞台风的霓虹发光。
  final bool glow;

  final String countdownCaption;
  final String restCaption;

  bool get isDark => brightness == Brightness.dark;

  /// 循环计数的文字。
  String loopLabel(int index, int total) => switch (id) {
    SkinId.classic => total == 0 ? '第 $index 遍' : '第 $index / $total 遍',
    SkinId.stage => total == 0 ? 'COMBO ×$index' : 'COMBO $index / $total',
    SkinId.manga => total == 0 ? '第 $index 遍！' : '第 $index / $total 遍！',
    SkinId.candy => total == 0 ? '♡ 第 $index 遍' : '♡ 第 $index / $total 遍',
  };

  /// 面板的装饰：漫画是墨线 + 硬阴影，糖果是白底柔光，舞台是半透明 + 细光边。
  BoxDecoration panel({Color? color, double? radius}) {
    final r = BorderRadius.circular(radius ?? this.radius);
    return BoxDecoration(
      color: color ?? surface,
      borderRadius: r,
      border: outlineWidth > 0
          ? Border.all(color: outline, width: outlineWidth)
          : null,
      boxShadow: [
        if (hardShadow) BoxShadow(color: ink, offset: const Offset(4, 4)),
        if (glow)
          BoxShadow(
            color: primary.withValues(alpha: 0.28),
            blurRadius: 18,
            spreadRadius: -4,
          ),
        if (!hardShadow && !glow)
          BoxShadow(
            color: primary.withValues(alpha: 0.18),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
      ],
    );
  }

  /// 最早的界面。颜色取自原来的 ColorScheme.fromSeed(青绿, 深色)，
  /// 主题本身在 toTheme 里原样重建。
  static const classic = Skin(
    id: SkinId.classic,
    name: '经典',
    tagline: '简洁深色',
    brightness: Brightness.dark,
    background: Color(0xFF0B0F10),
    backgroundAlt: Color(0xFF0B0F10),
    surface: Color(0xFF0E1514),
    surfaceHigh: Color(0xFF2F3635),
    ink: Color(0xFFDDE4E2),
    muted: Color(0xFFBEC9C6),
    primary: Color(0xFF80D5CB),
    onPrimary: Color(0xFF003733),
    secondary: Color(0xFFB1CCC7),
    colorA: kClassicA,
    colorB: kClassicB,
    videoBackground: Color(0xFF000000),
    displayFont: null,
    radius: 12,
    outline: Color(0x00000000),
    outlineWidth: 0,
    hardShadow: false,
    glow: false,
    countdownCaption: '',
    restCaption: '休息',
  );

  static const stage = Skin(
    id: SkinId.stage,
    name: '偶像打歌舞台',
    tagline: '夜空紫 + 应援棒霓虹',
    brightness: Brightness.dark,
    background: Color(0xFF150F33),
    backgroundAlt: Color(0xFF2B1B63),
    surface: Color(0xFF1E1747),
    surfaceHigh: Color(0xFF2E2468),
    ink: Color(0xFFF5F0FF),
    muted: Color(0xFFA79CCF),
    primary: Color(0xFFFF4FA3),
    onPrimary: Color(0xFFFFFFFF),
    secondary: Color(0xFF3FE0FF),
    colorA: Color(0xFF3FE0FF),
    colorB: Color(0xFFFFD34D),
    videoBackground: Color(0xFF07051A),
    displayFont: kFontHuangYou,
    radius: 18,
    outline: Color(0x553FE0FF),
    outlineWidth: 1,
    hardShadow: false,
    glow: true,
    countdownCaption: 'READY?',
    restCaption: '休息一下',
  );

  static const manga = Skin(
    id: SkinId.manga,
    name: '少女漫画分镜',
    tagline: '纸白 + 墨线 + 网点',
    brightness: Brightness.light,
    background: Color(0xFFFFFBF2),
    backgroundAlt: Color(0xFFFFD6E6),
    surface: Color(0xFFFFFFFF),
    surfaceHigh: Color(0xFFFFEEF4),
    ink: Color(0xFF1C1A24),
    muted: Color(0xFF6B6577),
    primary: Color(0xFFFF4F8E),
    onPrimary: Color(0xFFFFFFFF),
    secondary: Color(0xFF3D8BFF),
    colorA: Color(0xFF3D8BFF),
    colorB: Color(0xFFFF9F1C),
    videoBackground: Color(0xFF1C1A24),
    displayFont: kFontHuangYou,
    radius: 6,
    outline: Color(0xFF1C1A24),
    outlineWidth: 2.5,
    hardShadow: true,
    glow: false,
    countdownCaption: '预备——',
    restCaption: '喘口气',
  );

  static const candy = Skin(
    id: SkinId.candy,
    name: '软萌糖果',
    tagline: '草莓粉 + 薰衣草，圆滚滚',
    brightness: Brightness.light,
    background: Color(0xFFFFF4FA),
    backgroundAlt: Color(0xFFEDE4FF),
    surface: Color(0xFFFFFFFF),
    surfaceHigh: Color(0xFFFFE6F2),
    ink: Color(0xFF5A3657),
    muted: Color(0xFF9A7A97),
    primary: Color(0xFFFF6FB0),
    onPrimary: Color(0xFFFFFFFF),
    secondary: Color(0xFFA48BFF),
    colorA: Color(0xFFA48BFF),
    colorB: Color(0xFF3CCFA8),
    videoBackground: Color(0xFF2E1D33),
    displayFont: kFontCandyLatin,
    displayFallback: [kFontKuaiLe],
    radius: 28,
    outline: Color(0x00000000),
    outlineWidth: 0,
    hardShadow: false,
    glow: false,
    countdownCaption: '要开始啦',
    restCaption: '休息一下～',
  );

  static const all = [classic, stage, manga, candy];

  static Skin of(SkinId id) => all.firstWhere((s) => s.id == id);

  // ------------------------------------------------------------ ThemeData

  ThemeData toTheme() {
    if (id == SkinId.classic) {
      // 和改版前完全一样的主题。
      return ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: kClassicA,
          brightness: Brightness.dark,
        ),
        scaffoldBackgroundColor: background,
        useMaterial3: true,
      );
    }
    final scheme =
        ColorScheme.fromSeed(
          seedColor: primary,
          brightness: brightness,
        ).copyWith(
          primary: primary,
          onPrimary: onPrimary,
          secondary: secondary,
          // 种子色推出来的 container 在深色下发棕，手动调成皮肤色调。
          primaryContainer: Color.alphaBlend(
            primary.withValues(alpha: 0.28),
            surfaceHigh,
          ),
          onPrimaryContainer: ink,
          secondaryContainer: Color.alphaBlend(
            secondary.withValues(alpha: 0.28),
            surfaceHigh,
          ),
          onSecondaryContainer: ink,
          surface: surface,
          onSurface: ink,
          onSurfaceVariant: muted,
          surfaceContainerHighest: surfaceHigh,
          surfaceContainerHigh: surfaceHigh,
          surfaceContainer: surface,
          surfaceContainerLow: surface,
          outline: outlineWidth > 0 ? outline : muted.withValues(alpha: 0.5),
          outlineVariant: muted.withValues(alpha: 0.35),
        );

    final base = ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      scaffoldBackgroundColor: background,
    );
    final display = TextStyle(
      fontFamily: displayFont,
      fontFamilyFallback: displayFallback,
    );
    final text = base.textTheme
        .copyWith(
          displayLarge: base.textTheme.displayLarge?.merge(display),
          displayMedium: base.textTheme.displayMedium?.merge(display),
          displaySmall: base.textTheme.displaySmall?.merge(display),
          headlineLarge: base.textTheme.headlineLarge?.merge(display),
          headlineMedium: base.textTheme.headlineMedium?.merge(display),
          headlineSmall: base.textTheme.headlineSmall?.merge(display),
          titleLarge: base.textTheme.titleLarge?.merge(display),
          titleMedium: base.textTheme.titleMedium?.merge(display),
          labelLarge: base.textTheme.labelLarge?.merge(display),
        )
        .apply(bodyColor: ink, displayColor: ink);

    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(id == SkinId.manga ? radius : 999),
      side: outlineWidth > 0 && id == SkinId.manga
          ? BorderSide(color: outline, width: outlineWidth)
          : BorderSide.none,
    );
    final outlinedSide = BorderSide(
      color: id == SkinId.manga ? outline : primary.withValues(alpha: 0.7),
      width: id == SkinId.manga ? outlineWidth : 1.5,
    );
    final labelStyle = TextStyle(
      fontFamily: displayFont,
      fontFamilyFallback: displayFallback,
      fontSize: 16,
    );

    return base.copyWith(
      textTheme: text,
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: TextStyle(
          fontFamily: displayFont,
          fontFamilyFallback: displayFallback,
          fontSize: 24,
          color: ink,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primary,
          foregroundColor: onPrimary,
          disabledBackgroundColor: muted.withValues(alpha: 0.25),
          shape: shape,
          textStyle: labelStyle,
          elevation: 0,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: id == SkinId.manga ? ink : primary,
          backgroundColor: id == SkinId.stage ? null : surface,
          side: outlinedSide,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(
              id == SkinId.manga ? radius : 999,
            ),
          ),
          textStyle: labelStyle,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: id == SkinId.manga ? ink : primary,
          textStyle: TextStyle(
            fontFamily: displayFont,
            fontFamilyFallback: displayFallback,
            fontSize: 15,
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(foregroundColor: ink),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surface,
        selectedColor: id == SkinId.stage
            ? primary.withValues(alpha: 0.28)
            : surfaceHigh,
        labelStyle: TextStyle(
          fontFamily: displayFont,
          fontFamilyFallback: displayFallback,
          color: ink,
        ),
        side: id == SkinId.manga
            ? BorderSide(color: outline, width: 2)
            : BorderSide(color: muted.withValues(alpha: 0.35)),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            id == SkinId.manga ? radius : 999,
          ),
        ),
        checkmarkColor: primary,
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          backgroundColor: surface,
          foregroundColor: ink,
          selectedBackgroundColor: id == SkinId.stage
              ? primary.withValues(alpha: 0.3)
              : surfaceHigh,
          selectedForegroundColor: id == SkinId.manga ? ink : primary,
          side: id == SkinId.manga
              ? BorderSide(color: outline, width: 2)
              : BorderSide(color: muted.withValues(alpha: 0.35)),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(
              id == SkinId.manga ? radius : 999,
            ),
          ),
          textStyle: TextStyle(
            fontFamily: displayFont,
            fontFamilyFallback: displayFallback,
            fontSize: 15,
          ),
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: primary,
        thumbColor: primary,
        inactiveTrackColor: muted.withValues(alpha: 0.25),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? onPrimary : muted,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? primary : surfaceHigh,
        ),
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: outlineWidth > 0
              ? BorderSide(color: outline, width: outlineWidth)
              : BorderSide.none,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: background,
        modalBackgroundColor: background,
        dragHandleColor: muted,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(id == SkinId.manga ? radius : 28),
          ),
          side: id == SkinId.manga
              ? BorderSide(color: outline, width: outlineWidth)
              : BorderSide.none,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        titleTextStyle: TextStyle(
          fontFamily: displayFont,
          fontFamilyFallback: displayFallback,
          fontSize: 22,
          color: ink,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: outlineWidth > 0 && id == SkinId.manga
              ? BorderSide(color: outline, width: outlineWidth)
              : BorderSide.none,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: id == SkinId.stage ? surfaceHigh : ink,
        contentTextStyle: TextStyle(
          color: id == SkinId.stage ? ink : background,
          fontSize: 15,
        ),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            id == SkinId.manga ? radius : 999,
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(id == SkinId.manga ? radius : 18),
          borderSide: id == SkinId.manga
              ? BorderSide(color: outline, width: outlineWidth)
              : BorderSide(color: muted.withValues(alpha: 0.4)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(id == SkinId.manga ? radius : 18),
          borderSide: id == SkinId.manga
              ? BorderSide(color: outline, width: outlineWidth)
              : BorderSide(color: muted.withValues(alpha: 0.4)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(id == SkinId.manga ? radius : 18),
          borderSide: BorderSide(color: primary, width: 2.5),
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: primary,
        linearTrackColor: muted.withValues(alpha: 0.2),
      ),
    );
  }
}

/// 当前皮肤，保存在本地。
class SkinController extends ValueNotifier<Skin> {
  SkinController() : super(Skin.classic);

  static const _key = 'skin';

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final name = prefs.getString(_key);
      for (final s in Skin.all) {
        if (s.id.name == name) value = s;
      }
    } catch (_) {}
  }

  Future<void> select(SkinId id) async {
    value = Skin.of(id);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, id.name);
    } catch (_) {}
  }
}

/// 把皮肤放进组件树，子组件用 `SkinScope.of(context)` 取。
class SkinScope extends InheritedNotifier<SkinController> {
  const SkinScope({
    super.key,
    required SkinController controller,
    required super.child,
  }) : super(notifier: controller);

  static Skin of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<SkinScope>()
          ?.notifier
          ?.value ??
      Skin.classic;

  static SkinController controllerOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SkinScope>()!.notifier!;
}
