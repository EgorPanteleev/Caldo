import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/screens/settings_screen.dart';
import 'package:caldo/screens/surfaces_preview.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart';
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/look_preset.dart';
import 'package:caldo/widgets/desk.dart';
import 'package:caldo/l10n/strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final linux = TargetPlatformVariant.only(TargetPlatform.linux);

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => Look.current = Look.defaults);

  Future<SettingsProvider> openAppearance(WidgetTester tester) async {
    tester.view.physicalSize = const Size(Desk.breakpoint, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = SettingsProvider();
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: Consumer<SettingsProvider>(
          builder: (context, settings, _) => MaterialApp(
            themeMode: settings.themeMode,
            theme: AppTheme.light(settings.accent, look: settings.look),
            darkTheme: AppTheme.dark(settings.accent, look: settings.look),
            builder: (context, child) => Desk(wide: true, child: child!),
            home: const SettingsScreen(),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    return settings;
  }

  Finder tile(String name) => find.descendant(
    of: find.byTooltip(name),
    matching: find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.selected != null,
    ),
  );

  testWidgets('the standalone surface sample follows a tried look', (
    tester,
  ) async {
    final settings = SettingsProvider();
    addTearDown(settings.dispose);
    final saved = settings.look;
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: MaterialApp(
          theme: AppTheme.dark(settings.accent, look: saved),
          home: const SurfacesPreview(surface: Surface.faint),
        ),
      ),
    );

    const colour = Color(0xFF986334);
    final sample = find.text(S.current.searchHint);
    expect(tester.widget<Text>(sample).style!.color, isNot(colour));
    settings.tryLook(saved.withColour(Surface.faint, Brightness.dark, colour));
    await tester.pump();

    expect(tester.widget<Text>(sample).style!.color, colour);
    expect(settings.look, saved);
  });

  testWidgets('a covered preview waits until its route returns', (
    tester,
  ) async {
    final settings = SettingsProvider();
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: MaterialApp(
          theme: AppTheme.dark(settings.accent),
          home: const SurfacesPreview(surface: Surface.faint),
        ),
      ),
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(MaterialPageRoute<void>(builder: (_) => const SizedBox()));
    await tester.pumpAndSettle();
    final sample = find.text(S.current.searchHint, skipOffstage: false);
    final covered = tester.widget<Text>(sample);
    const colour = Color(0xFF986334);
    settings.tryLook(
      settings.look.withColour(Surface.faint, Brightness.dark, colour),
    );
    await tester.pump();
    expect(tester.widget<Text>(sample), same(covered));
    navigator.pop();
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(sample).style!.color, colour);
  }, variant: linux);

  testWidgets('wide Appearance offers built-ins before its theme controls', (
    tester,
  ) async {
    final settings = await openAppearance(tester);
    final dark = tile('Dark');
    final white = tile('White');
    final midnight = tile('Midnight Glass');
    expect(dark.hitTestable(), findsOneWidget);
    expect(white.hitTestable(), findsOneWidget);
    expect(midnight.hitTestable(), findsOneWidget);
    expect(tile('Indigo'), findsNothing);
    expect(tester.getTopLeft(dark).dy, tester.getTopLeft(white).dy);
    expect(tester.getTopLeft(dark).dy, tester.getTopLeft(tile('Graphite')).dy);
    expect(
      tester.getTopLeft(midnight).dy,
      greaterThan(tester.getTopLeft(dark).dy),
    );
    for (final name in ['Daylight Glass', 'Ember Glass', 'Nightfall Glass']) {
      expect(tile(name).hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(midnight).dy, tester.getTopLeft(tile(name)).dy);
    }
    expect(
      tester.getBottomLeft(dark).dy,
      lessThan(tester.getTopLeft(find.text('Theme')).dy),
    );
    expect(tester.widget<Semantics>(dark).properties.selected, isFalse);

    await tester.tap(white);
    await tester.pumpAndSettle();
    expect(
      settings.presetInForce,
      LookPreset.builtIn.singleWhere((preset) => preset.name == 'White'),
    );
    expect(tester.widget<Semantics>(white).properties.selected, isTrue);
    expect(Theme.of(tester.element(white)).brightness, Brightness.light);
    expect(find.text('Appearance'), findsNWidgets(2));
    expect(find.text('Surfaces'), findsOneWidget);
  }, variant: linux);

  testWidgets('wide Appearance applies Daylight Glass from the gallery', (
    tester,
  ) async {
    final settings = await openAppearance(tester);
    final daylight = tile('Daylight Glass');
    await tester.tap(daylight);
    await tester.pumpAndSettle();

    expect(settings.presetInForce?.name, 'Daylight Glass');
    expect(tester.widget<Semantics>(daylight).properties.selected, isTrue);
    expect(Theme.of(tester.element(daylight)).brightness, Brightness.light);
    expect(settings.presets, isEmpty);
    final reopened = SettingsProvider();
    addTearDown(reopened.dispose);
    await reopened.load();
    expect(reopened.presetInForce, same(settings.presetInForce));
  }, variant: linux);

  testWidgets('the wide preset gallery keeps saved looks and their actions', (
    tester,
  ) async {
    final settings = await openAppearance(tester);
    final saved = LookPreset(
      name: 'Indigo',
      themeMode: ThemeMode.dark,
      accent: AppAccent.byId('teal'),
      look: Look.defaults.withColour(
        Surface.sidebar,
        Brightness.dark,
        const Color(0xFF1F3932),
      ),
    );
    await tester.runAsync(() => settings.addPresets([saved]));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Presets'));
    await tester.pumpAndSettle();
    final indigo = tile(saved.name);
    expect(indigo, findsOneWidget);
    expect(indigo.hitTestable(), findsOneWidget);
    expect(find.text('Save current appearance'), findsOneWidget);
    expect(find.text('Paste preset'), findsOneWidget);

    await tester.tap(indigo);
    await tester.pumpAndSettle();
    expect(settings.presetInForce, saved);
    expect(settings.accent.id, 'teal');
    expect(tester.widget<Semantics>(indigo).properties.selected, isTrue);

    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Rename'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();
    final exported = LookPreset.fromText(copied!).single;
    expect(exported.name, saved.name);
    expect(exported.matches(saved.themeMode, saved.accent, saved.look), isTrue);
  }, variant: linux);
}
