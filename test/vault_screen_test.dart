import 'package:caldo/db/database.dart';
import 'package:caldo/l10n/strings.dart';
import 'package:caldo/models/secret.dart';
import 'package:caldo/providers/vault_provider.dart';
import 'package:caldo/screens/vault_screen.dart';
import 'package:caldo/services/sealing.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/widgets/glass.dart';
import 'package:caldo/widgets/screen_header.dart';
import 'package:caldo/widgets/vault_sheets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/test_db.dart';

/// The vault's screens and sheets, on a small phone in every language: a
/// word that does not fit is an overflow, which fails the test.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initTestDatabase);

  late AppDatabase db;
  late VaultProvider vault;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final dir = await databaseFactory.getDatabasesPath();
    await databaseFactory.deleteDatabase('$dir/vault_screen.db');
    db = AppDatabase.named('vault_screen.db');
    vault = VaultProvider(db: db, kdf: Kdf.quick);
  });

  tearDown(() async {
    S.use('en');
    vault.dispose();
    await db.close();
  });

  Future<void> pumpVault(WidgetTester tester, String code) async {
    tester.view.physicalSize = const Size(960, 1920);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    // Read in real time; the screen's own start then finds it done.
    await tester.runAsync(vault.start);
    await tester.pumpWidget(
      ChangeNotifierProvider<VaultProvider>.value(
        value: vault,
        child: MaterialApp(
          locale: Locale(code),
          supportedLocales: S.supported,
          localizationsDelegates: const [
            S.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.dark(AppAccent.presets.first),
          home: const VaultScreen(),
        ),
      ),
    );
    await settle(tester);
  }

  for (final code in S.names.keys) {
    testWidgets('the vault fits in ${S.names[code]}', (tester) async {
      final s = S.forCode(code);
      await pumpVault(tester, code);
      expect(find.text(s.vaultSetUpTitle), findsOneWidget);

      await tester.runAsync(() async {
        await vault.create('master pass');
        await vault.save(
          const Secret(
            title: 'A rather long name for a bank account',
            login: 'someone.with.a.long.address@example.com',
            password: 'correct horse battery staple',
            website: 'https://bank.example.com/login',
            notes: 'Security questions: the first school.',
            fields: [SecretField(name: 'PIN', value: '0451', hidden: true)],
          ),
        );
        // One from a vault made elsewhere, which this one cannot open.
        await db.putSecret(
          uuid: Sealing.uuid(),
          keyId: 'elsewhere',
          sealed: 'sealed',
          createdAt: 0,
        );
        await vault.reload();
      });
      await settle(tester);
      expect(find.text(s.vaultSealedElsewhere(1)), findsOneWidget);

      await tester.tap(find.text('A rather long name for a bank account'));
      await settle(tester);
      expect(find.text(s.vaultEdit), findsOneWidget);
      await tester.tap(find.text(s.vaultEdit));
      await settle(tester);
      expect(find.text(s.vaultAddField), findsOneWidget);
      await tester.tap(find.byKey(secretGenerateKey));
      await settle(tester);
      expect(find.text(s.vaultUse), findsOneWidget);
      await tester.tap(find.text(s.vaultUse));
      await settle(tester);
      Navigator.of(tester.element(find.text(s.vaultAddField))).pop();
      await settle(tester);
      Navigator.of(tester.element(find.text(s.vaultEdit))).pop();
      await settle(tester);

      await tester.tap(find.byTooltip(s.vaultSettings));
      await settle(tester);
      expect(find.text(s.vaultChangePassword), findsOneWidget);
      expect(find.text(s.vaultSettings), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      await tester.tap(find.byIcon(Icons.arrow_back));
      await settle(tester);

      await tester.tap(find.byTooltip(s.vaultLock));
      await settle(tester);
      expect(find.text(s.vaultLocked), findsOneWidget);
    });
  }

  Finder field(String label) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText == label,
  );

  Future<void> tapText(WidgetTester tester, String label) async {
    final button = find.text(label).last;
    await tester.ensureVisible(button);
    await tester.tap(button);
    await settle(tester);
  }

  testWidgets('New secret keeps its header and actions above the keyboard', (
    tester,
  ) async {
    await pumpVault(tester, 'en');
    await tester.runAsync(() => vault.create('master pass'));
    await settle(tester);
    await tester.tap(find.byTooltip('New secret'));
    await settle(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('New secret'), findsOneWidget);
    final back = find.byIcon(Icons.arrow_back);
    final header = tester.getRect(back);

    tester.view.viewInsets = const FakeViewPadding(bottom: 840);
    await settle(tester);
    await tester.ensureVisible(field('Notes'));
    await settle(tester);
    expect(tester.getRect(back), header);
    expect(tester.getBottomLeft(find.text('Save')).dy, lessThan(360));
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(find.text('Give it a name').hitTestable(), findsOneWidget);
    await tester.enterText(field('Notes'), 'Unsaved');
    await tester.tap(back);
    await settle(tester);
    expect(vault.secrets, isEmpty);
    expect(find.byTooltip('New secret'), findsOneWidget);
  });

  testWidgets('locking closes Vault settings and its password prompt', (
    tester,
  ) async {
    await pumpVault(tester, 'en');
    await tester.runAsync(() => vault.create('master pass'));
    await settle(tester);
    await tester.tap(find.byTooltip('Vault settings'));
    await settle(tester);
    await tapText(tester, 'Change master password');
    expect(field('Current password'), findsOneWidget);

    vault.lock();
    await tester.pumpAndSettle();
    expect(field('Current password'), findsNothing);
    expect(find.text('Vault settings'), findsNothing);
    expect(find.byKey(vaultPasswordKey).hitTestable(), findsOneWidget);
  });

  testWidgets(
    'a card keeps masked fields through save, lock and a type change',
    (tester) async {
      await pumpVault(tester, 'en');
      await tester.runAsync(() => vault.create('master pass'));
      await settle(tester);
      await tester.tap(find.byTooltip('New secret'));
      await settle(tester);
      await tester.enterText(find.byKey(secretTitleKey), 'Travel');
      await tapText(tester, 'Account');
      await tapText(tester, 'Payment card');
      expect(field('Login'), findsNothing);
      expect(field('Password'), findsNothing);
      expect(field('Website'), findsNothing);
      expect(
        tester.widget<TextField>(field('Card number')).obscureText,
        isTrue,
      );
      await tester.enterText(field('Card number'), '4321000011112222');
      await tester.enterText(field('Security code'), '046');
      await tapText(tester, 'Save');
      await until(tester, () => vault.secrets.isNotEmpty);
      await settle(tester);
      vault.lock();
      await settle(tester);
      await tester.runAsync(() => vault.unlock('master pass'));
      await settle(tester);
      final card = vault.secrets.single;
      expect(card.kind, SecretKind.card);
      expect(card.website, isEmpty);
      expect(card.fields.map((f) => f.slot), [
        SecretSlot.cardNumber,
        SecretSlot.securityCode,
      ]);
      expect(card.fields.every((f) => f.hidden), isTrue);
      expect(card.matches('11112222'), isFalse);
      await tester.enterText(find.byType(TextField), 'payment card');
      await tester.pump();
      await tapText(tester, 'Travel');
      expect(find.text('4321000011112222'), findsNothing);
      expect(find.text('046'), findsNothing);
      await tester.tap(find.byTooltip('Show').last);
      await tester.pump();
      expect(find.text('046'), findsOneWidget);
      await tapText(tester, 'Edit');
      await tapText(tester, 'Payment card');
      await tapText(tester, 'PIN');
      expect(field('Card number'), findsOneWidget);
      expect(field('Expiry (MM/YY)'), findsNothing);
      await tester.enterText(field('PIN'), '0304');
      await tapText(tester, 'Save');
      await until(tester, () => vault.secrets.single.kind == SecretKind.pin);
      await settle(tester);
      expect(vault.secrets.single.fields.map((f) => f.value), [
        '4321000011112222',
        '046',
        '0304',
      ]);
      expect(find.text('046'), findsNothing);
      expect(find.text('0304'), findsNothing);
    },
  );

  testWidgets('add, tap and remove a website on a note', (tester) async {
    final calls = <MethodCall>[];
    const channel = MethodChannel('caldo/updates');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return calls.length > 1;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await pumpVault(tester, 'en');
    await tester.runAsync(() => vault.create('master pass'));
    await settle(tester);
    await tester.tap(find.byTooltip('New secret'));
    await settle(tester);
    await tapText(tester, 'Account');
    await tapText(tester, 'Wi-Fi');
    expect(field('Network name'), findsOneWidget);
    expect(field('Password'), findsOneWidget);
    await tapText(tester, 'Wi-Fi');
    await tapText(tester, 'Secure note');
    expect(field('Network name'), findsNothing);
    expect(field('Password'), findsNothing);
    await tester.enterText(find.byKey(secretTitleKey), 'Paper');
    await tester.enterText(field('Notes'), 'Keep this private');
    await tapText(tester, 'Add website');
    await tester.enterText(field('Website'), 'site.example/sign-in');
    await tapText(tester, 'Save');
    await until(tester, () => vault.secrets.isNotEmpty);
    await settle(tester);
    expect(vault.secrets.single.kind, SecretKind.note);
    await tapText(tester, 'Paper');
    expect(calls, isEmpty);
    expect(find.byTooltip('Open website'), findsOneWidget);
    await tapText(tester, 'site.example/sign-in');
    expect(calls.single.method, 'open');
    expect(calls.single.arguments, {'url': 'https://site.example/sign-in'});
    expect(find.text('Couldn’t open this website'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.open_in_new_rounded));
    await settle(tester);
    expect(calls, hasLength(2));
    expect(find.text('Couldn’t open this website'), findsNothing);
    await tapText(tester, 'Edit');
    await tester.tap(find.byTooltip(S.forCode('en').remove));
    await tester.pump();
    await tapText(tester, 'Save');
    await until(tester, () => vault.secrets.single.website.isEmpty);
    await settle(tester);
    expect(find.byTooltip('Open website'), findsNothing);
    expect(vault.secrets.single.notes, 'Keep this private');
  });

  testWidgets('locking dismisses the picker, editor and entry together', (
    tester,
  ) async {
    await pumpVault(tester, 'en');
    await tester.runAsync(() async {
      await vault.create('master pass');
      await vault.setLockAfter(0);
      await vault.save(const Secret(title: 'Router', website: 'file:///local'));
    });
    await settle(tester);
    await tapText(tester, 'Router');
    expect(find.byTooltip('Open website'), findsNothing);
    expect(find.byTooltip('Copy'), findsOneWidget);
    await tapText(tester, 'Edit');
    await tapText(tester, 'Account');
    expect(find.text('Entry type'), findsOneWidget);
    vault.didChangeAppLifecycleState(AppLifecycleState.paused);
    expect(vault.state, VaultState.locked);
    await tester.pump();
    expect(find.byKey(secretTitleKey), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Entry type'), findsNothing);
    expect(find.byKey(secretTitleKey), findsNothing);
    expect(find.text('Router'), findsNothing);
    expect(find.byKey(vaultPasswordKey).hitTestable(), findsOneWidget);
  });

  testWidgets('a vault is made, filled and locked from the screen', (
    tester,
  ) async {
    await pumpVault(tester, 'en');
    expect(tester.widget<GlassTop>(find.byType(GlassTop)).fade, 0);
    expect(
      tester.getSize(find.byType(ScreenHeader)).height,
      greaterThanOrEqualTo(60),
    );
    await tester.enterText(find.byKey(vaultPasswordKey), 'short');
    await tester.enterText(find.byKey(vaultRepeatKey), 'short');
    await tester.tap(find.byKey(vaultGoKey));
    await settle(tester);
    expect(find.text('At least 8 characters'), findsOneWidget);

    await tester.enterText(find.byKey(vaultPasswordKey), 'master pass');
    await tester.enterText(find.byKey(vaultRepeatKey), 'master pas');
    await tester.tap(find.byKey(vaultGoKey));
    await settle(tester);
    expect(find.text("The passwords don't match"), findsOneWidget);

    await tester.enterText(find.byKey(vaultRepeatKey), 'master pass');
    await tester.tap(find.byKey(vaultGoKey));
    await until(tester, () => vault.state == VaultState.open);
    expect(find.text('Nothing here yet'), findsOneWidget);

    await tester.tap(find.byTooltip('New secret'));
    await settle(tester);
    await tester.enterText(find.byKey(secretTitleKey), 'Mail');
    await tester.tap(find.text('Save'));
    await until(tester, () => vault.secrets.isNotEmpty);
    await settle(tester);
    expect(find.text('Mail'), findsOneWidget);
    expect(vault.secrets.single.title, 'Mail');

    await tester.runAsync(() => vault.save(const Secret(title: 'Wi-Fi')));
    await settle(tester);
    expect(find.text('Wi-Fi'), findsOneWidget);
    expect(find.byType(Divider), findsNothing);

    await tester.tap(find.byTooltip('Lock'));
    await tester.pump();
    expect(find.text('Mail'), findsNothing);
    final password = find.byKey(vaultPasswordKey);
    final startX = tester.getTopLeft(password).dx;
    await tester.pump(const Duration(milliseconds: 60));
    final midX = tester.getTopLeft(password).dx;
    await settle(tester);
    expect(midX, inExclusiveRange(startX, tester.getTopLeft(password).dx));
    await tester.enterText(find.byKey(vaultPasswordKey), 'wrong pass');
    await tester.tap(find.byKey(vaultGoKey));
    await until(
      tester,
      () => find.text('That is not the master password').evaluate().isNotEmpty,
    );
    await tester.enterText(find.byKey(vaultPasswordKey), 'master pass');
    await tester.tap(find.byKey(vaultGoKey));
    await until(tester, () => vault.state == VaultState.open);
    await settle(tester);
    expect(find.text('Mail'), findsOneWidget);
  });
}

/// Pumps in real time until [done], as a write a tap set going finishes
/// out of fake time's reach.
Future<void> until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  expect(done(), isTrue);
}

/// Advances the route transitions after the caller has awaited the write.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}
