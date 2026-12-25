// Listenjar's brand core, the one listenjar.com uses: DESIGN.md at the
// listenjar root records it and apps/web/src/styles/app.css ships it. The
// app's own layer on it is apps/desktop/DESIGN.md: paper pages take the
// website's paper side (the dashboard: warm paper ground, white panels with
// soft shadows), or in dark mode the core's ink, while show, episode and Now
// Playing pages are sleeves in both, their artwork full-bleed over a ground
// sampled from it, under glass controls that fold with the finger. One periwinkle accent for everything you can press,
// and the platform's own UI face set heavy and tight for headings. Import as
// `brand`.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';

import 'menu.dart';

// Colours (DESIGN.md "Colors").
const paper = Color(0xFFF5F4F0);
const paperDeep = Color(0xFFEBE9E3);
const ink = Color(0xFF0A0B0F);
const line = Color(0x14111217);
const fg = Color(0xFF1C1D20);
const fgSoft = Color(0xFF5B5E69);

/// Disabled text and decorative arrows only: 3.3:1 on white.
const fgFaint = Color(0xFF8A8D98);
const accent = Color(0xFF5165EE);
const accentHover = Color(0xFF4054E0);
const lavender = Color(0xFFE7E4FC);
const mist = Color(0xFFEEF0FD);
const danger = Color(0xFFD4483F);
const white = Color(0xFFFFFFFF);

// The ink side (DESIGN.md "Neutral", "The Two-Tone Rule"): the player's own
// surfaces, where listening
// happens; and every page's in dark mode.
const inkRaised = Color(0xFF15161C);

/// What floats over ink: menus opened from the player, a step above
/// [inkRaised] so they read over the glows without a shadow.
const inkFloat = Color(0xFF1D1E27);
const inkLine = Color(0x17FFFFFF);
const inkTile = Color(0x0DFFFFFF);
const snow = Color(0xFFF3F4F7);
const snowSoft = Color(0xFFA5A8B6);
const snowFaint = Color(0xFF8B8E9C);
const accentLight = Color(0xFF8F9CFF);
const violet = Color(0xFF8E79FD);

/// The accent as a wash on ink, as [mist] is on paper.
const tintOnInk = Color(0x425165EE);
const ok = Color(0xFF377D40);
const okOnInk = Color(0xFF7FD08A);
const dangerOnInk = Color(0xFFFF8A80);

/// Float: dark cards and the mini player (DESIGN.md "Shadow Vocabulary").
const shadowFloat = BoxShadow(
  color: Color(0x470A0B0F),
  offset: Offset(0, 24),
  blurRadius: 48,
  spreadRadius: -18,
);

/// The ink panel's two glows: periwinkle top-left, violet bottom-right.
const inkGlow = [
  RadialGradient(center: Alignment(-0.9, -1), radius: 1.1, colors: [Color(0x4D5165EE), Color(0x005165EE)]),
  RadialGradient(center: Alignment(1, 1.1), radius: 1.0, colors: [Color(0x408E79FD), Color(0x008E79FD)]),
];

/// An ink surface with its glows, for the player; [ground] is what they glow
/// on.
Widget inkSurface({required Widget child, BorderRadius? radius, Color ground = ink}) => bars(
  Palette.ink,
  child: DecoratedBox(
    decoration: BoxDecoration(color: ground, borderRadius: radius),
    child: DecoratedBox(
      decoration: BoxDecoration(gradient: inkGlow[0], borderRadius: radius),
      child: DecoratedBox(
        decoration: BoxDecoration(gradient: inkGlow[1], borderRadius: radius),
        child: child,
      ),
    ),
  ),
);

/// What the system's bars, the status bar and Android's navigation bar, look
/// like where they're over [child], a ground of [palette]: every ground says
/// so itself (DESIGN.md "System bars"), and whichever is under a bar wins.
Widget bars(Palette palette, {required Widget child}) => AnnotatedRegion<SystemUiOverlayStyle>(
  value: palette.onInk ? _barsOnInk : _barsOnPaper,
  child: child,
);

// No colour of their own: the page runs on under them. iOS asks how bright
// what's under its status bar is, Android how bright the icons are.
const _barsOnInk = SystemUiOverlayStyle(
  statusBarColor: Color(0x00000000),
  statusBarBrightness: Brightness.dark,
  statusBarIconBrightness: Brightness.light,
  systemNavigationBarColor: Color(0x00000000),
  systemNavigationBarIconBrightness: Brightness.light,
);
const _barsOnPaper = SystemUiOverlayStyle(
  statusBarColor: Color(0x00000000),
  statusBarBrightness: Brightness.light,
  statusBarIconBrightness: Brightness.dark,
  systemNavigationBarColor: Color(0x00000000),
  systemNavigationBarIconBrightness: Brightness.dark,
);

// Corners (DESIGN.md "Shapes").
const radiusCard = 28.0;
const radiusSheet = 22.0;
const radiusTile = 18.0;

// Shadows: long, soft and tinted (DESIGN.md "Shadow Vocabulary").
const shadowSoft = BoxShadow(
  color: Color(0x2E171A38),
  offset: Offset(0, 12),
  blurRadius: 32,
  spreadRadius: -14,
);
const shadowAccent = BoxShadow(
  color: Color(0xE65165EE),
  offset: Offset(0, 10),
  blurRadius: 24,
  spreadRadius: -12,
);

/// The web's 150ms ease-out-expo.
const quick = Duration(milliseconds: 150);
const easeOutExpo = Cubic(0.16, 1, 0.3, 1);

/// The global focus ring: 2px periwinkle outside the control.
const focusSide = BorderSide(color: accent, width: 2, strokeAlign: BorderSide.strokeAlignOutside);

/// [focusSide] while unfocused: the same ring at alpha 0. Flutter's lerps
/// don't premultiply alpha, so a fade from BorderSide.none (transparent
/// black) or `Color(0x00000000)` passes through dark grey; animate between
/// opaque colours, or from the target colour at alpha 0 (DESIGN.md, "The
/// Opaque Fade Rule").
const focusSideOff = BorderSide(color: Color(0x005165EE), width: 2, strokeAlign: BorderSide.strokeAlignOutside);

/// A heading in the display voice: weight 700, tracked tight.
TextStyle _display(double size, double height, [double tracking = -0.03]) => TextStyle(
  fontSize: size,
  fontWeight: FontWeight.w700,
  height: height,
  letterSpacing: size * tracking,
);

/// The platform's own face (SF Pro, Segoe UI, Roboto): no font ships.
TextTheme _face() => Typography.material2021(platform: defaultTargetPlatform).black;

/// Material's theme for pages of [p]: [Palette.paper] in light mode,
/// [Palette.ink] in dark.
ThemeData theme(Palette p) => menuTheme(_theme(p), p.menu);

ThemeData _theme(Palette p) {
  final text = _face()
    .merge(TextTheme(
      headlineMedium: _display(36, 1.1),
      titleLarge: _display(20, 1.2, -0.02),
      titleMedium: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, height: 1.3, letterSpacing: 0),
      bodyLarge: const TextStyle(fontSize: 17, height: 1.55, letterSpacing: 0),
      bodyMedium: const TextStyle(fontSize: 16, height: 1.55, letterSpacing: 0),
      bodySmall: const TextStyle(fontSize: 14, height: 1.45, letterSpacing: 0),
      labelLarge: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, height: 1, letterSpacing: 0),
    ))
    .apply(bodyColor: p.fg, displayColor: p.fg);
  return ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme(
      brightness: p.brightness,
      primary: p.link,
      onPrimary: p.onInk ? ink : white,
      secondary: p.link,
      onSecondary: p.onInk ? ink : white,
      error: p.danger,
      onError: p.onInk ? ink : white,
      surface: p.ground,
      onSurface: p.fg,
      onSurfaceVariant: p.fgSoft,
      outline: p.line,
      outlineVariant: p.line,
    ),
    scaffoldBackgroundColor: p.ground,
    textTheme: text,
    splashFactory: NoSplash.splashFactory,
    textSelectionTheme: TextSelectionThemeData(cursorColor: p.link, selectionColor: p.tintHover),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStateProperty.fromMap({WidgetState.hovered: p.fgSoft, WidgetState.any: p.fgFaint}),
      radius: const Radius.circular(8),
      thickness: const WidgetStatePropertyAll(6),
    ),
    // Material turns both inside out, white over ink: they float as menus do.
    snackBarTheme: p.onInk
      ? SnackBarThemeData(
          backgroundColor: inkFloat,
          contentTextStyle: text.bodyMedium,
          actionTextColor: accentLight,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(4)),
            side: BorderSide(color: inkLine),
          ),
        )
      : null,
    tooltipTheme: p.onInk
      ? TooltipThemeData(
          decoration: BoxDecoration(
            color: inkFloat,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: inkLine),
          ),
          textStyle: const TextStyle(color: snow),
        )
      : null,
  );
}

/// The Two-Tone Rule (DESIGN.md "Colors"): every colour a surface has, for
/// paper and for ink. Sleeves set ink with [Surface]; every other page and
/// sheet is [paper] in light mode and [ink] in dark. Components take
/// [Surface.of] and never the constants above, so the same row reads on a
/// page in both modes and on a show's sleeve.
final class Palette {
  const Palette._({
    required this.onInk,
    required this.ground,
    required this.sheet,
    required this.panelSheet,
    required this.fg,
    required this.fgSoft,
    required this.fgFaint,
    required this.link,
    required this.line,
    required this.hover,
    required this.held,
    required this.press,
    required this.panel,
    required this.well,
    required this.track,
    required this.tint,
    required this.tintHover,
    required this.onTint,
    required this.ok,
    required this.danger,
  });

  final bool onInk;

  /// A page.
  final Color ground;

  /// A sheet or a dialog.
  final Color sheet;

  /// A sheet that holds panels, as a page does.
  final Color panelSheet;
  final Color fg;
  final Color fgSoft;
  final Color fgFaint;

  /// The accent as text and icons: periwinkle on paper, light on ink.
  final Color link;
  final Color line;

  /// A row or button under the pointer.
  final Color hover;

  /// A button held down, or holding its menu open; a quiet one under the
  /// pointer.
  final Color held;

  /// A row held down.
  final Color press;

  /// The surface rows sit on, and a quiet control on the page itself.
  final Color panel;

  /// A box inside a panel or a sheet: a text field, a link, a list.
  final Color well;

  /// Empty progress and loading tracks.
  final Color track;

  /// The accent as a wash, the same under the pointer, and what's on it.
  final Color tint;
  final Color tintHover;
  final Color onTint;
  final Color ok;
  final Color danger;

  static const paper = _paperPalette;
  static const ink = _inkPalette;

  MenuTone get menu => onInk ? MenuTone.ink : MenuTone.paper;
  Brightness get brightness => onInk ? Brightness.dark : Brightness.light;

  /// The web's `button(tone, size)` (apps/web/src/components/ui.ts): solid,
  /// 600 weight, hover a step darker, deep paper when disabled; on ink a step
  /// lighter, and dimmed. Accent is the one primary action per view; wrap it
  /// in [accentShadow]. Ink is the solid button beside it, white on ink. Tint
  /// is a second way on beside accent: periwinkle as a wash, with no shadow.
  /// Danger does what can't be undone, once asked.
  ButtonStyle button(Tone tone, [ButtonSize size = ButtonSize.md]) {
    final (background, hover, foreground) = switch (tone) {
      Tone.accent => (accent, accentHover, white),
      Tone.ink => onInk ? (snow, white, _ink) : (_ink, const Color(0xFF23252D), white),
      Tone.quiet => onInk ? (inkTile, held, snow) : (_paper, held, fg),
      Tone.tint => (tint, tintHover, onInk ? snow : onTint),
      Tone.danger => (_danger, const Color(0xFFBD3B33), white),
    };
    final (height, side, radius, font) = switch (size) {
      ButtonSize.sm => (38.0, 18.0, 12.0, 14.0),
      ButtonSize.md => (44.0, 20.0, 14.0, 15.0),
    };
    final content = WidgetStateProperty.fromMap({WidgetState.disabled: tone == Tone.danger ? white : fgFaint, WidgetState.any: foreground});
    return ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(0, height)),
      padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: side)),
      visualDensity: VisualDensity.standard,
      textStyle: WidgetStatePropertyAll(_face().labelLarge!.copyWith(
        fontSize: font,
        fontWeight: FontWeight.w600,
        height: 1,
        letterSpacing: 0,
      )),
      backgroundColor: WidgetStateProperty.fromMap({
        WidgetState.disabled: tone == Tone.danger ? _danger.withValues(alpha: 0.6) : onInk ? const Color(0x1FFFFFFF) : paperDeep,
        WidgetState.hovered: hover,
        WidgetState.any: background,
      }),
      foregroundColor: content,
      iconColor: content,
      overlayColor: const WidgetStatePropertyAll(Color(0x00000000)),
      elevation: const WidgetStatePropertyAll(0),
      shape: WidgetStateProperty.resolveWith((states) => RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: states.contains(WidgetState.focused) ? focusSide : focusSideOff,
      )),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      animationDuration: quick,
    );
  }

  /// The solid circle that plays: ink on paper, white on ink.
  ButtonStyle get play => IconButton.styleFrom(
    backgroundColor: onInk ? white : _ink,
    foregroundColor: onInk ? _ink : white,
    hoverColor: onInk ? paperDeep : const Color(0xFF23252D),
    shape: const CircleBorder(),
  );
}

// What [Palette]'s own names hide in it.
const _paper = paper;
const _ink = ink;
const _danger = danger;

const _paperPalette = Palette._(
  onInk: false,
  ground: paper,
  sheet: white,
  panelSheet: paper,
  fg: fg,
  fgSoft: fgSoft,
  fgFaint: fgFaint,
  link: accent,
  line: line,
  hover: mist,
  held: paperDeep,
  press: lavender,
  panel: white,
  well: paper,
  track: paperDeep,
  tint: mist,
  tintHover: lavender,
  onTint: accentHover,
  ok: ok,
  danger: danger,
);

const _inkPalette = Palette._(
  onInk: true,
  ground: ink,
  sheet: inkRaised,
  panelSheet: inkRaised,
  fg: snow,
  fgSoft: snowSoft,
  fgFaint: snowFaint,
  link: accentLight,
  line: inkLine,
  hover: Color(0x14FFFFFF),
  held: Color(0x1AFFFFFF),
  press: Color(0x1FFFFFFF),
  panel: inkTile,
  well: inkTile,
  track: inkLine,
  tint: tintOnInk,
  tintHover: Color(0x615165EE),
  onTint: accentLight,
  ok: okOnInk,
  danger: dangerOnInk,
);

/// Says which [Palette] the widgets under it draw with, whatever the mode;
/// under none, the mode's: paper in light, ink in dark.
final class Surface extends InheritedWidget {
  const Surface({super.key, required this.palette, required super.child});
  final Palette palette;

  static Palette of(BuildContext context) =>
    context.dependOnInheritedWidgetOfExactType<Surface>()?.palette
      ?? (Theme.brightnessOf(context) == Brightness.dark ? Palette.ink : Palette.paper);

  @override
  bool updateShouldNotify(Surface oldWidget) => palette != oldWidget.palette;
}

// Glass (DESIGN.md "Glass Vocabulary"): a tint, a 16px blur at saturation
// 150% and a hairline, always together.
const glassDark = Color(0xD10E0F14);
const glassClear = Color(0x660E0F14);
const glassLight = Color(0xCCFFFFFF);
const glassBlur = 16.0;

/// The app's three timed speeds besides [quick] (apps/desktop/DESIGN.md):
/// a glass changing tone, a label resizing its pill, a flight.
const toneSpeed = Duration(milliseconds: 300);
const labelSpeed = Duration(milliseconds: 200);
const flightSpeed = Duration(milliseconds: 420);

/// A show's glow (apps/desktop/DESIGN.md "Colors"): the artwork's most
/// vivid hue, lifted to a light that reads as light on ink: saturation at
/// least 0.55, lightness 0.50–0.62. It only ever shines on ink, at
/// [glowAlpha], the way the core's periwinkle and violet glows do.
Color glow(Color vivid) {
  final hsl = HSLColor.fromColor(vivid);
  return hsl
    .withSaturation(hsl.saturation.clamp(0.55, 0.85))
    .withLightness(hsl.lightness.clamp(0.50, 0.62))
    .toColor();
}

/// How strongly a show's glow shines on ink.
const glowAlpha = 0.32;

enum Tone { accent, ink, quiet, tint, danger }

enum ButtonSize { sm, md }

/// The accent shadow under an enabled accent button.
Widget accentShadow({required bool enabled, required Widget child}) => DecoratedBox(
  decoration: BoxDecoration(
    borderRadius: BorderRadius.circular(14),
    boxShadow: enabled ? const [shadowAccent] : null,
  ),
  child: child,
);

/// A dashboard panel: white, 28px corners, the soft shadow; on ink a faint
/// tile, with none.
Widget panel({required Widget child, double padding = 28}) => Builder(builder: (context) {
  final p = Surface.of(context);
  return DecoratedBox(
    decoration: BoxDecoration(
      color: p.panel,
      borderRadius: BorderRadius.circular(radiusCard),
      boxShadow: p.onInk ? null : const [shadowSoft],
    ),
    child: Padding(padding: EdgeInsets.all(padding), child: child),
  );
});
