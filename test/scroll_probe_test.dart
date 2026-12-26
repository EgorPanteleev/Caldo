import 'dart:io';
import 'dart:ui' show AppLifecycleState, Size;

import 'package:caldo/db/database.dart';
import 'package:caldo/screens/home_screen.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/theme/look.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart' show SnackBar;
import 'package:shared_preferences/shared_preferences.dart';

import '../integration_test/scroll_probe.dart' as probe;
import 'support/test_db.dart';

final class _Files extends IOOverrides {
  @override
  File createFile(String path) {
    if (path.startsWith('/proc/') || path.startsWith('/sys/')) {
      throw FileSystemException('Unavailable', path);
    }
    return super.createFile(path);
  }

  @override
  Directory createDirectory(String path) {
    if (path.startsWith('/sys/')) {
      throw FileSystemException('Unavailable', path);
    }
    return super.createDirectory(path);
  }
}

void main() {
  setUpAll(() async {
    await initTestDatabase();
    // Complete the first open before the simulated clock races through the run.
    await AppDatabase.instance.database;
  });
  for (final button in [
    'Run test',
    'Pull past edges',
    'Long scroll (46 seconds)',
    'Compare row groups (72 seconds)',
  ]) {
    testWidgets('$button finishes every case without GPU counters', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.8125;
      addTearDown(tester.view.reset);
      addTearDown(() {
        IOOverrides.global = null;
        Look.current = Look.defaults;
        Agents.instance
          ..signedInForTest = null
          ..talksForTest = null
          ..chats = const []
          ..workers = const []
          ..projects = const []
          ..loaded = false;
      });
      IOOverrides.global = _Files();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      await tester.pumpWidget(const probe.ScrollProbe());
      await tester.tap(find.text(button));
      await tester.pump();
      var wasHome = false;
      for (var i = 0; i < 780; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(SnackBar), findsNothing);
        if (find.text('Copy results').evaluate().isNotEmpty) break;
        final home = find.byType(HomeScreen).evaluate().isNotEmpty;
        if (home && !wasHome) {
          // Drain Calendar's month query before advancing the simulated clock.
          await tester.runAsync(() async {
            final db = await AppDatabase.instance.database;
            await db.rawQuery('SELECT 1');
          });
        }
        wasHome = home;
      }
      expect(find.textContaining('Stopped'), findsNothing);
      if (!button.startsWith('Compare') && button != 'Pull past edges') {
        expect(find.textContaining('Midnight Glass shell'), findsOneWidget);
      }
      if (button.startsWith('Compare')) {
        expect(find.textContaining('Midnight Glass chat x1'), findsOneWidget);
        expect(find.textContaining('Midnight Glass chat x3'), findsOneWidget);
      }
      for (final theme in ['Dark', 'Dark Frost', 'Midnight Glass']) {
        for (final page in ['list', 'chat']) {
          expect(find.textContaining('$theme $page'), findsOneWidget);
        }
      }
    });
  }
}
