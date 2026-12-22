import 'package:flutter/material.dart';

import 'effect_settings.dart';
import 'look.dart';
import 'page_slide.dart';
import 'tweaks.dart';
import '../widgets/surface_box.dart';

/// Obsidian-inspired palette: refined charcoal surfaces, thin borders,
/// muted text, and a violet→indigo accent.
///
/// The greys are as close to neutral as they get. An earlier set carried a
/// few points of extra blue in every surface, which over a whole screen read
/// as a violet wash rather than as grey.
class AppColors {
  // Accent (violet → indigo)
  static const accent = Color(0xFF7B61E8);

  // Dark surfaces. The ground is one near-black shared with the calendar (two
  // shades put a seam down the screen), a little grey rather than true black,
  // which was asked off as too stark. Everything above it is a raised grey,
  // lifted with it so the steps between them stay as they were.
  static const darkBg = Color(0xFF111112); // app background / content
  static const darkSidebar = Color(
    0xFF17171A,
  ); // the menu, lifted off the ground
  static const darkPanel = Color(0xFF1C1C1F); // cards / fields
  static const darkPanelHi = Color(0xFF26262A); // hovered / elevated
  static const darkField = Color(0xFF2C2C31); // the quick-add row, on black
  static const darkBorder = Color(0xFF2A2A2E); // hairline borders

  // Dark text
  static const darkText = Color(0xFFE9E9EB);
  static const darkMuted = Color(0xFF9B9BA1);
  static const darkFaint = Color(0xFF6A6A70);

  // Light surfaces
  static const lightBg = Color(0xFFF7F7F8);
  static const lightSidebar = Color(0xFFEFEFF1);
  static const lightPanel = Color(0xFFFFFFFF);
  static const lightPanelHi = Color(0xFFF1F1F3);
  static const lightField = Color(0xFFE6E6EB);
  static const lightBorder = Color(0xFFE4E4E8);

  static const lightText = Color(0xFF18181B);

  /// The colours that say something, the same in either theme: as set on
  /// Surfaces' Signals page ([Signal]), else as built. Getters, so what
  /// reads the theme is drawn again with them. They were an admin's to try
  /// in Debug; now anyone's.
  static Color signal(Signal signal) =>
      Look.current.signalOf(signal) ?? signal.stock;

  static Color get danger => signal(Signal.danger);
  static Color get overdue => signal(Signal.overdue);

  /// Saturdays, Sundays and public holidays in the calendar.
  static Color get weekend => signal(Signal.weekend);
  static Color get holiday => signal(Signal.holiday);

  /// A chat held by the account's usage limit: amber, as nothing else is,
  /// so it reads as neither at work (green) nor wrong (red).
  static Color get limit => signal(Signal.limit);

  /// A task in progress (`InProgressBadge`).
  static Color get inProgress => signal(Signal.inProgress);

  /// A task's priority, high to low.
  static Color get priorityHigh => signal(Signal.priorityHigh);
  static Color get priorityMedium => signal(Signal.priorityMedium);
  static Color get priorityLow => signal(Signal.priorityLow);
}

/// Extra semantic colors resolved per-brightness, exposed via [AppTheme.of].
/// A [ThemeExtension] so the colours lerp smoothly during theme changes.
class AppPalette extends ThemeExtension<AppPalette> {
  final Color bg;
  final Color sidebar;
  final Color panel;
  final Color panelHi;

  /// The quick-add field and the button beside it. A filled grey rather than
  /// an outline on the ground: against true black an outlined pill read as a
  /// hole in the screen, and the pair are the one thing down there to press.
  final Color field;

  final Color border;
  final Color text;
  final Color muted;
  final Color faint;

  /// The calendar's own ground, set apart from the rest of the app.
  final Color calendar;

  /// The outline set on Surfaces' Outlines page, at its own alpha, or null
  /// as built ([rim]).
  final Color? rimSet;

  const AppPalette({
    required this.bg,
    required this.sidebar,
    required this.panel,
    required this.panelHi,
    required this.field,
    required this.border,
    required this.text,
    required this.muted,
    required this.faint,
    required this.calendar,
    this.rimSet,
  });

  /// The rim round the tab bar, its plus, and the add field and its button.
  /// In the field's grey it was a step off the bar's own fill and all but
  /// gone on a phone; measured off another app's bar the user pointed at,
  /// the edge there is two and a half times as bright as the fill inside
  /// it, and about a point and a half wide. Made of the field and the muted
  /// words as built, so it follows them when they are set; its own once
  /// set, at its own alpha, so it can be faded or taken away.
  Color get rim => rimSet ?? defaultRim;

  /// The outline's unset colour, also used to fill the inner add button.
  Color get defaultRim => Color.lerp(field, muted, 0.26)!;

  /// The pill behind the picked tab, as built: a step quieter than the
  /// rim round it, so the rim still reads round the picked tab.
  Color get tabSelection => Color.lerp(field, muted, 0.18)!;

  static const dark = AppPalette(
    bg: AppColors.darkBg,
    sidebar: AppColors.darkSidebar,
    panel: AppColors.darkPanel,
    panelHi: AppColors.darkPanelHi,
    field: AppColors.darkField,
    border: AppColors.darkBorder,
    text: AppColors.darkText,
    muted: AppColors.darkMuted,
    faint: AppColors.darkFaint,
    calendar: AppColors.darkBg,
  );

  static const light = AppPalette(
    bg: AppColors.lightBg,
    sidebar: AppColors.lightSidebar,
    panel: AppColors.lightPanel,
    panelHi: AppColors.lightPanelHi,
    field: AppColors.lightField,
    border: AppColors.lightBorder,
    text: AppColors.lightText,
    muted: Color(0xFF5C5D6B),
    faint: Color(0xFF9394A1),
    calendar: Color(0xFFFFFFFF),
  );

  @override
  AppPalette copyWith({
    Color? bg,
    Color? sidebar,
    Color? panel,
    Color? panelHi,
    Color? field,
    Color? border,
    Color? text,
    Color? muted,
    Color? faint,
    Color? calendar,
    Color? rim,
  }) => AppPalette(
    bg: bg ?? this.bg,
    sidebar: sidebar ?? this.sidebar,
    panel: panel ?? this.panel,
    panelHi: panelHi ?? this.panelHi,
    field: field ?? this.field,
    border: border ?? this.border,
    text: text ?? this.text,
    muted: muted ?? this.muted,
    faint: faint ?? this.faint,
    calendar: calendar ?? this.calendar,
    rimSet: rim ?? rimSet,
  );

  /// This with the colour named [field], as [Tweaks.palette] names them,
  /// set to [colour].
  AppPalette withField(String field, Color colour) => switch (field) {
    'bg' => copyWith(bg: colour),
    'sidebar' => copyWith(sidebar: colour),
    'panel' => copyWith(panel: colour),
    'panelHi' => copyWith(panelHi: colour),
    'field' => copyWith(field: colour),
    'border' => copyWith(border: colour),
    'text' => copyWith(text: colour),
    'muted' => copyWith(muted: colour),
    'faint' => copyWith(faint: colour),
    'calendar' => copyWith(calendar: colour),
    'rim' => copyWith(rim: colour),
    _ => throw ArgumentError(field),
  };

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return AppPalette(
      bg: Color.lerp(bg, other.bg, t)!,
      sidebar: Color.lerp(sidebar, other.sidebar, t)!,
      panel: Color.lerp(panel, other.panel, t)!,
      panelHi: Color.lerp(panelHi, other.panelHi, t)!,
      field: Color.lerp(field, other.field, t)!,
      border: Color.lerp(border, other.border, t)!,
      text: Color.lerp(text, other.text, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      faint: Color.lerp(faint, other.faint, t)!,
      calendar: Color.lerp(calendar, other.calendar, t)!,
      rimSet: rimSet == null && other.rimSet == null
          ? null
          : Color.lerp(rim, other.rim, t),
    );
  }
}

/// A selectable accent identity: a main colour, a lighter "soft" variant,
/// and the two-colour gradient used on prominent surfaces.
class AppAccent {
  final String id;
  final String label;
  final Color color;
  final Color soft;
  final Color gradientEnd;

  const AppAccent({
    required this.id,
    required this.label,
    required this.color,
    required this.soft,
    required this.gradientEnd,
  });

  LinearGradient get gradient => LinearGradient(
    colors: [color, gradientEnd],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  /// Available accent choices shown in Settings.
  static const presets = <AppAccent>[
    AppAccent(
      id: 'violet',
      label: 'Violet',
      color: Color(0xFF7B61E8),
      soft: Color(0xFF9C87F0),
      gradientEnd: Color(0xFF5B4BC4),
    ),
    AppAccent(
      id: 'blue',
      label: 'Blue',
      color: Color(0xFF3B7DD8),
      soft: Color(0xFF6BA1E6),
      gradientEnd: Color(0xFF2A5FAE),
    ),
    AppAccent(
      id: 'teal',
      label: 'Teal',
      color: Color(0xFF16A394),
      soft: Color(0xFF43C0B2),
      gradientEnd: Color(0xFF0E7F87),
    ),
    AppAccent(
      id: 'green',
      label: 'Green',
      color: Color(0xFF35A06A),
      soft: Color(0xFF5CBE8B),
      gradientEnd: Color(0xFF267E52),
    ),
    AppAccent(
      id: 'amber',
      label: 'Amber',
      color: Color(0xFFD99A2B),
      soft: Color(0xFFECBA5E),
      gradientEnd: Color(0xFFDB7A33),
    ),
    AppAccent(
      id: 'pink',
      label: 'Pink',
      color: Color(0xFFD9528A),
      soft: Color(0xFFE87FAA),
      gradientEnd: Color(0xFFB43A6D),
    ),
  ];

  static AppAccent byId(String? id) =>
      presets.firstWhere((a) => a.id == id, orElse: () => presets.first);
}

/// ThemeExtension carrying the active accent so widgets can read it via
/// `AppTheme.accentOf(context)` and re-theme when it changes.
class AccentColors extends ThemeExtension<AccentColors> {
  final Color color;
  final Color soft;
  final Gradient gradient;

  const AccentColors({
    required this.color,
    required this.soft,
    required this.gradient,
  });

  factory AccentColors.from(AppAccent a) =>
      AccentColors(color: a.color, soft: a.soft, gradient: a.gradient);

  @override
  AccentColors copyWith({Color? color, Color? soft, Gradient? gradient}) =>
      AccentColors(
        color: color ?? this.color,
        soft: soft ?? this.soft,
        gradient: gradient ?? this.gradient,
      );

  @override
  AccentColors lerp(ThemeExtension<AccentColors>? other, double t) {
    if (other is! AccentColors) return this;
    return AccentColors(
      color: Color.lerp(color, other.color, t)!,
      soft: Color.lerp(soft, other.soft, t)!,
      gradient: Gradient.lerp(gradient, other.gradient, t) ?? gradient,
    );
  }
}

class AppTheme {
  /// Semantic palette for the current brightness. Use in widgets:
  /// `final p = AppTheme.of(context);`
  static AppPalette of(BuildContext context) {
    return Theme.of(context).extension<AppPalette>() ??
        (Theme.of(context).brightness == Brightness.dark
            ? AppPalette.dark
            : AppPalette.light);
  }

  /// The active accent colours (from the [AccentColors] theme extension).
  static AccentColors accentOf(BuildContext context) =>
      Theme.of(context).extension<AccentColors>() ??
      AccentColors.from(AppAccent.presets.first);

  static ThemeData dark(AppAccent accent, {Look look = Look.defaults}) =>
      _build(
        Brightness.dark,
        paletteFor(Brightness.dark, look),
        Tweaks.instance.applyToAccent(accent),
        look,
      );

  static ThemeData light(AppAccent accent, {Look look = Look.defaults}) =>
      _build(
        Brightness.light,
        paletteFor(Brightness.light, look),
        Tweaks.instance.applyToAccent(accent),
        look,
      );

  /// The palette of [brightness] with [look]'s colours, and an admin's
  /// tried ones over those.
  static AppPalette paletteFor(Brightness brightness, Look look) {
    final base = brightness == Brightness.dark
        ? AppPalette.dark
        : AppPalette.light;
    return Tweaks.instance.applyTo(
      look.applyTo(base, brightness),
      brightness.name,
    );
  }

  /// A button drawn on [Surface.buttons]: [built] is
  /// the colour it was built in, kept until the surface's own is set. Ink
  /// is painted under whatever a button's background is built of, so the
  /// press is a wash of [ink] laid over it instead of a ripple — which is
  /// why the stock buttons, with nothing set, keep Material's own.
  static ButtonLayerBuilder _buttonLayer({
    required Color built,
    required Color ink,
    required BorderRadius radius,
  }) => (context, states, child) {
    if (states.contains(WidgetState.disabled)) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: built.a == 0 ? null : ink.withValues(alpha: 0.12),
          borderRadius: radius,
        ),
        child: child,
      );
    }
    final wash = states.contains(WidgetState.pressed)
        ? 0.16
        : states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused)
        ? 0.08
        : 0.0;
    return SurfaceBox(
      surface: Surface.buttons,
      colour: built,
      radius: radius,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          color: wash == 0 ? null : ink.withValues(alpha: wash),
        ),
        child: child,
      ),
    );
  };

  static ThemeData _build(
    Brightness brightness,
    AppPalette p,
    AppAccent accent,
    Look look,
  ) {
    final buttonColour = look.colourOf(Surface.buttons, brightness);
    final customButtons =
        buttonColour != null || look.effectsSet(Surface.buttons);
    // Both styles share the chosen fill. Pick ink for that fill over the
    // screen so a light or dark choice keeps its labels legible.
    final buttonInk = buttonColour == null
        ? null
        : Color.alphaBlend(buttonColour, p.bg).computeLuminance() > 0.179
        ? Colors.black
        : Colors.white;
    const buttonRadius = BorderRadius.all(Radius.circular(10));
    final scheme =
        ColorScheme.fromSeed(
          seedColor: accent.color,
          brightness: brightness,
        ).copyWith(
          primary: accent.color,
          surface: p.bg,
          onSurface: p.text,
          outline: p.border,
        );

    // The platform's own font, not one of our own.
    //
    // It was Inter, downloaded by `google_fonts` on first launch. Two things
    // were wrong with that: the calendar sat beside other calendars on the
    // same phone and did not look like them — every one of those uses the
    // system font, which is what a date is expected to be set in — and an
    // emulator with no network silently falls back to Roboto, so nothing
    // checked by eye here was ever showing the font the app actually shipped.
    final baseText = ThemeData(
      brightness: brightness,
    ).textTheme.apply(bodyColor: p.text, displayColor: p.text);

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      // As a phone has them, said outright: left unsaid, a desktop draws
      // every button, row and field a size tighter and takes the margin
      // off what is tapped, and every screen here was measured as a phone
      // lays it out.
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      extensions: [AccentColors.from(accent), p],
      scaffoldBackgroundColor: p.bg,
      canvasColor: p.bg,
      pageTransitionsTheme: PageSlide.theme,
      textTheme: baseText,
      dividerColor: p.border,
      dividerTheme: DividerThemeData(color: p.border, thickness: 1, space: 1),
      appBarTheme: AppBarTheme(
        backgroundColor: p.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: p.text,
          fontSize: 20,
          fontWeight: FontWeight.w700,
        ),
        iconTheme: IconThemeData(color: p.muted),
      ),
      cardTheme: CardThemeData(
        color: p.panel,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: p.border),
        ),
        margin: EdgeInsets.zero,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.panel,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: p.border),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.panel,
        hintStyle: TextStyle(color: p.faint),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 14,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: p.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: p.border),
        ),
        // Focus is said in the neutral, a step up from the resting outline.
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: p.muted, width: 1.5),
        ),
        floatingLabelStyle: TextStyle(color: p.muted),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: p.text,
        selectionColor: p.text.withValues(alpha: 0.25),
        selectionHandleColor: p.text,
      ),
      // The controls are neutral. The accent was on every selected segment,
      // every focused field and both buttons of every dialog, and on a dark
      // screen that was most of the colour there was — "too many accent
      // colours". It is kept for the few things that are an action to take
      // (Undo, Update), a thing being touched (a clock wheel under the
      // finger), and the switches, which were asked to keep it: a switch
      // that is on is the one control whose state is read from across the
      // room.
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: p.text),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: customButtons ? Colors.transparent : p.text,
          foregroundColor: buttonInk ?? p.bg,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: const RoundedRectangleBorder(borderRadius: buttonRadius),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
          backgroundBuilder: customButtons
              ? _buttonLayer(
                  built: p.text,
                  ink: buttonInk ?? p.bg,
                  radius: buttonRadius,
                )
              : null,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: buttonInk ?? p.text,
          side: BorderSide(color: p.border),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: const RoundedRectangleBorder(borderRadius: buttonRadius),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
          // A configured fill also goes behind the outlined button.
          backgroundBuilder: customButtons
              ? _buttonLayer(
                  built: Colors.transparent,
                  ink: buttonInk ?? p.text,
                  radius: buttonRadius,
                )
              : null,
        ),
      ),
      // A desktop's menus — what a right click on a card opens — a step
      // above the ground they open over, rimmed as the dialogs are.
      popupMenuTheme: PopupMenuThemeData(
        color: p.panelHi,
        surfaceTintColor: Colors.transparent,
        elevation: 10,
        shadowColor: Colors.black,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: p.border),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: p.panelHi,
        contentTextStyle: TextStyle(color: p.text),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}
