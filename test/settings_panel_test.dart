import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/widgets/settings_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a settings panel hosts both row sizes and keeps their actions', (
    tester,
  ) async {
    const regular = Key('regular');
    const compact = Key('compact');
    final pressed = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first),
        home: Scaffold(
          body: SettingsPanel(
            label: 'Options',
            footnote: 'Changes apply immediately',
            children: [
              SettingsRow(
                key: regular,
                icon: Icons.settings_outlined,
                title: 'Settings row',
                onTap: () => pressed.add('settings'),
              ),
              SettingsRow.compact(
                key: compact,
                icon: Icons.calendar_month,
                title: 'Calendar row',
                onTap: () => pressed.add('calendar'),
              ),
            ],
          ),
        ),
      ),
    );

    final regularRow = find.byKey(regular);
    final compactRow = find.byKey(compact);
    expect(tester.getSize(regularRow).height, 58);
    expect(tester.getSize(compactRow).height, 54);
    expect(
      tester.getBottomLeft(regularRow).dy,
      tester.getTopLeft(compactRow).dy,
    );
    expect(find.text('Options'), findsOneWidget);
    expect(find.text('Changes apply immediately'), findsOneWidget);
    await tester.tap(regularRow);
    await tester.tap(compactRow);
    expect(pressed, ['settings', 'calendar']);
  });
}
