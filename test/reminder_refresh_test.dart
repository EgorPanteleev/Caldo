import 'dart:convert';

import 'package:caldo/db/database.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/services/background.dart';
import 'package:caldo/services/reminders.dart';
import 'package:caldo_worker/utils/days.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_db.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initTestDatabase);
  tearDownAll(AppDatabase.instance.close);

  test(
    'a timezone job retries failed bookings and keeps shown reminders',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      SharedPreferences.setMockInitialValues({});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const timeZone = MethodChannel('flutter_timezone');
      const notifications = MethodChannel(
        'dexterous.com/flutter/local_notifications',
      );
      addTearDown(() {
        messenger.setMockMethodCallHandler(timeZone, null);
        messenger.setMockMethodCallHandler(notifications, null);
      });

      String? zone;
      messenger.setMockMethodCallHandler(timeZone, (call) async {
        expect(call.method, 'getLocalTimezone');
        return zone ?? (throw PlatformException(code: 'zone-unavailable'));
      });

      final day = CivilDate.of(addDays(DateTime.now(), 2));
      final first = await AppDatabase.instance.insert(
        Task(title: 'First reminder', listId: 1, createdAt: 0, dueDate: day),
      );
      final second = await AppDatabase.instance.insert(
        Task(title: 'Second reminder', listId: 1, createdAt: 1, dueDate: day),
      );
      final shown = {first.id!};
      final pending = {first.id!: 'old time', second.id!: 'old time'};
      final occurrences = <int, String>{};
      var clears = 0;
      var failNextBooking = true;
      messenger.setMockMethodCallHandler(notifications, (call) async {
        switch (call.method) {
          case 'initialize' || 'canScheduleExactNotifications':
            return true;
          case 'createNotificationChannel':
            return null;
          case 'cancelAllPendingNotifications':
            clears++;
            pending.clear();
            return null;
          case 'zonedSchedule':
            expect(clears, greaterThan(0));
            if (failNextBooking) {
              failNextBooking = false;
              throw PlatformException(code: 'alarm-unavailable');
            }
            final args = call.arguments as Map;
            final id = args['id'] as int;
            pending[id] = args['scheduledDateTime'] as String;
            final payload = jsonDecode(args['payload'] as String) as Map;
            occurrences[id] = payload['occurrence'] as String;
            return null;
          case 'cancel':
            final id = (call.arguments as Map)['id'] as int;
            pending.remove(id);
            shown.remove(id);
            return null;
          case 'cancelAll':
            pending.clear();
            shown.clear();
            return null;
          default:
            fail('Unexpected notification call: ${call.method}');
        }
      });

      expect(
        await Background.refreshDates(),
        isFalse,
        reason: 'zone lookup failed',
      );
      expect(clears, 0);
      zone = 'Europe/Berlin';
      expect(
        await Background.refreshDates(),
        isFalse,
        reason: 'booking failed after cancellation',
      );
      expect(clears, 1);
      expect(pending, isEmpty);
      expect(shown, {first.id!});

      expect(await Background.refreshDates(), isTrue);
      expect(clears, 2);
      expect(pending.keys, unorderedEquals([first.id, second.id]));
      final berlin = pending[first.id];

      zone = null;
      expect(await Background.refreshDates(), isFalse);
      expect(clears, 2);
      expect(pending[first.id], berlin);

      zone = 'America/Los_Angeles';
      expect(await Background.refreshDates(), isTrue);
      expect(clears, 3);
      expect(pending.keys, unorderedEquals([first.id, second.id]));
      expect(pending[first.id], isNot(berlin));
      expect(shown, {first.id!});

      // A regular diff also needs to see a change of epoch when the local
      // wall time stays at the same hour, without a pending-alarm reset.
      final pacific = pending[first.id];
      zone = 'Europe/Berlin';
      final reminders = Reminders.instance;
      expect(await reminders.refreshZone(), isTrue);
      expect(await reminders.sync([first, second]), isTrue);
      expect(pending[first.id], berlin);
      expect(pending[first.id], isNot(pacific));
      expect(clears, 3);

      // Undo can change the occurrence while leaving the alarm time and
      // every visible string intact. Refresh the action token in that case.
      final reopened = first.copyWith(tickMark: 'undo');
      expect(occurrences[first.id], first.occurrence);
      expect(await reminders.sync([reopened, second]), isTrue);
      expect(pending[first.id], berlin);
      expect(occurrences[first.id], reopened.occurrence);
      expect(clears, 3);
    },
  );
}
