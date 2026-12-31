import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/screens/settings_screen.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/widgets/glass.dart';
import 'package:caldo/widgets/screen_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Settings stays centered while the first row fades behind it', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1080, 2745);
    tester.view.devicePixelRatio = 2.75;
    tester.view.padding = const FakeViewPadding(top: 96);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => SettingsProvider(),
        child: MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final title = find.byKey(screenTitleKey);
    final row = find.text('Screens');
    final center = tester.getCenter(title);
    final start = tester.getCenter(row);
    expect(center.dx, tester.getCenter(find.byType(SettingsScreen)).dx);
    expect(center.dy, greaterThan(96 / 2.75));
    expect(find.byType(FadingBlur), findsNothing);

    final list = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    expect(list.maxScrollExtent, greaterThanOrEqualTo(64));
    Future<void> scroll(double offset) async {
      list.jumpTo(offset);
      await tester.pumpAndSettle();
      expect(tester.getCenter(title), center);
      expect(tester.getCenter(row).dy, closeTo(start.dy - offset, 0.01));
    }

    await scroll(32);
    final blur = find.byType(GradedBlur).first;
    final partial = tester.widget<GradedBlur>(blur).most;
    expect(partial, greaterThan(0));
    await scroll(64);
    expect(tester.widget<GradedBlur>(blur).most, greaterThan(partial));
    expect(tester.getRect(find.byType(FadingBlur)).top, greaterThan(center.dy));
    expect(row.hitTestable(), findsNothing);
    await scroll(0);
    expect(find.byType(FadingBlur), findsNothing);
    expect(row.hitTestable(), findsOneWidget);
  });
}
