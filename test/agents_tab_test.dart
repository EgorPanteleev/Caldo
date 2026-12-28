import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show GestureSettings;

import 'package:caldo/l10n/strings.dart';
import 'package:caldo/models/chat_quote.dart';
import 'package:caldo_worker/mcp/reach.dart';
import 'package:caldo_worker/mcp/usage.dart';
import 'package:caldo_worker/models/chat_context.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/models/task_list.dart';
import 'package:caldo/providers/settings_provider.dart';
import 'package:caldo/providers/task_provider.dart';
import 'package:caldo/screens/agent_chat_widgets.dart'
    show ChatLogo, chatInfoLine;
import 'package:caldo/screens/agents_screen.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/services/attachments.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart' show Effect, EffectKind, Surface;
import 'package:caldo/theme/look.dart';
import 'package:caldo/theme/look_preset.dart';
import 'package:caldo/widgets/surface_places.dart';
import 'package:caldo/widgets/chat_bubbles.dart';
import 'package:caldo/widgets/chat_composer.dart';
import 'package:caldo/widgets/chat_bubble_frame.dart';
import 'package:caldo/widgets/chat_reply_indicator.dart';
import 'package:caldo/widgets/chat_selection.dart';
import 'package:caldo/widgets/chat_usage.dart';
import 'package:caldo/widgets/desk.dart';
import 'package:caldo/widgets/glass.dart';
import 'package:caldo/widgets/islands.dart';
import 'package:caldo/widgets/limit_ring.dart';
import 'package:caldo/widgets/markdown_text.dart' show MarkdownText;
import 'package:caldo/widgets/quick_add_bar.dart'
    show BarFoot, BarRoom, KeyboardGap;
import 'package:caldo/widgets/selection.dart';
import 'package:caldo/widgets/settings_glyph.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:caldo/utils/dates.dart';
import 'package:caldo/widgets/talk_view.dart';
import 'package:caldo/widgets/terminal_keys.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ClipRRectLayer;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';
import 'package:xterm/xterm.dart' show TerminalView, TerminalViewState;

import 'support/text_runs.dart';

void main() {
  group('the tab', () {
    test('groups chats by priority and promotes a newly finished turn', () {
      final now = DateTime.utc(2026, 11, 25);
      Chat chat(String id, ChatState state, int minutes, {int? pinned}) => Chat(
        id: id,
        agent: 'codex',
        state: state,
        updatedAt: now.add(Duration(minutes: minutes)),
        pinnedAt: pinned == null ? null : now.add(Duration(minutes: pinned)),
      );

      final chats = [
        chat('finished', ChatState.finished, 5),
        chat('limited', ChatState.limited, 4),
        chat('working', ChatState.running, 3),
        chat('your turn', ChatState.yourTurn, 1),
        chat('question', ChatState.asking, 2),
        chat('pinned earlier', ChatState.asking, 7, pinned: 0),
        chat('pinned later', ChatState.finished, 0, pinned: 1),
        chat('ready', ChatState.idle, 8),
      ];
      List<String> ids(Iterable<Chat> chats) => [
        for (final chat in Chat.listOrder(chats)) chat.id,
      ];

      expect(ids(chats), [
        'pinned later',
        'pinned earlier',
        'question',
        'your turn',
        'working',
        'limited',
        'ready',
        'finished',
      ]);
      expect(
        ids([
          for (final current in chats)
            if (current.id == 'working')
              chat('working', ChatState.finished, 9)
            else
              current,
        ]),
        [
          'pinned later',
          'pinned earlier',
          'question',
          'your turn',
          'limited',
          'ready',
          'working',
          'finished',
        ],
      );
    });

    setUp(() => SharedPreferences.setMockInitialValues({}));
    tearDown(() {
      S.use('en');
      Agents.instance.workers = const [];
      Agents.instance.rules = const [];
      Agents.instance.projects = const [];
      Agents.instance.accounts = const [];
    });

    Future<void> showCommandField(WidgetTester tester) async {
      final s = S.forCode('en');
      await tester.tap(find.byTooltip(s.chatMore));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.shellCommandEditor));
      await tester.pumpAndSettle();
    }

    Future<void> pump(
      WidgetTester tester,
      String code,
      Widget home, {
      ThemeData? theme,
      bool wide = false,
    }) async {
      tester.view.physicalSize = wide
          ? const Size(1240, 780)
          : const Size(960, 1920);
      tester.view.devicePixelRatio = wide ? 1 : 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(code),
          supportedLocales: S.supported,
          localizationsDelegates: const [
            S.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: theme ?? AppTheme.dark(AppAccent.presets.first),
          home: wide ? Desk(wide: true, child: home) : home,
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
    }

    const deletionWarning =
        'All subchats will also be deleted, including those not shown in the list. '
        'This cannot be undone.';

    for (final loaded in [1, 2]) {
      final missing = loaded == 1 ? 'child' : 'grandchild';
      testWidgets(
        'both Linux delete menus warn about an unloaded $missing',
        (tester) async {
          final now = DateTime.now();
          Chat chat(String id, String? parent, int daysAgo) => Chat(
            id: id,
            title: id,
            parentId: parent,
            agent: 'codex',
            workerId: 'desk',
            inChat: true,
            state: ChatState.ended,
            updatedAt: now.subtract(Duration(days: daysAgo)),
          );
          final history = [
            chat('Parent', null, 0),
            chat('Child', 'Parent', 10),
            chat('Grandchild', 'Child', 20),
          ];
          final agents = Agents.instance
            ..signedInForTest = true
            ..loaded = true
            ..talksForTest = ((id) => TalkFeed.held(id, const []))
            ..chats = history.take(loaded).toList();
          addTearDown(() {
            agents
              ..signedInForTest = null
              ..loaded = false
              ..talksForTest = null
              ..chats = const [];
          });
          await pump(tester, 'en', const AgentsScreen(), wide: true);
          expect(agents.subchatsOf('Parent'), hasLength(loaded - 1));

          Future<void> checkWarning(String action) async {
            await tester.pumpAndSettle();
            await tester.tap(find.text(action));
            await tester.pumpAndSettle();
            expect(find.text(deletionWarning), findsOneWidget);
            await tester.tap(find.text('Cancel'));
            await tester.pumpAndSettle();
          }

          await tester.tap(
            find.text('Parent'),
            buttons: kSecondaryMouseButton,
            kind: PointerDeviceKind.mouse,
          );
          await checkWarning('Delete');
          await tester.tap(find.text('Parent'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('More'));
          await checkWarning('Delete chat');
          expect(agents.chats, hasLength(loaded));
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant.only(TargetPlatform.linux),
      );
    }

    testWidgets(
      'Linux chat menu acts on the clicked row and confirms family deletion',
      (tester) async {
        final now = DateTime.now();
        final agents = Agents.instance
          ..signedInForTest = true
          ..loaded = true
          ..talksForTest = ((id) => TalkFeed.held(id, const []))
          ..workers = [
            AgentWorker(
              id: 'desk',
              name: 'Desk',
              seenAt: now,
              dirs: const [],
              agents: const [
                AgentKind(id: 'codex', label: 'Codex', talks: true),
              ],
            ),
          ]
          ..chats = [
            for (final id in ['Parent', 'Child', 'Other'])
              Chat(
                id: id,
                title: id,
                parentId: id == 'Child' ? 'Parent' : null,
                agent: 'codex',
                workerId: 'desk',
                inChat: true,
                state: ChatState.ended,
                updatedAt: now,
              ),
          ];
        addTearDown(() {
          agents
            ..signedInForTest = null
            ..loaded = false
            ..talksForTest = null
            ..chats = const [];
        });
        await pump(tester, 'en', const AgentsScreen(), wide: true);

        Future<void> tap(String label) async {
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
        }

        Future<void> menu() async {
          await tester.tap(
            find.text('Parent'),
            buttons: kSecondaryMouseButton,
            kind: PointerDeviceKind.mouse,
          );
          await tester.pumpAndSettle();
        }

        await tap('Child');
        await menu();
        expect(tester.widget<Text>(find.text('New chat')).style?.fontSize, 13);
        await tap('New chat');
        final form = find.byType(NewChatScreen);
        expect(tester.widget<NewChatScreen>(form).parent, isNull);
        expect(tester.getSize(form).width, lessThan(500));
        await tap('Cancel');
        expect(
          tester.widget<ChatScreen>(find.byType(ChatScreen)).chat,
          'Child',
        );

        final writes = <String>[];
        final deleted = Completer<void>();
        final client = (await tester.runAsync(
          () async => SupabaseClient(
            'https://example.invalid',
            'anon',
            authOptions: const AuthClientOptions(autoRefreshToken: false),
            httpClient: MockClient((request) async {
              if (request.url.pathSegments.last == 'chats') {
                writes.add(
                  '${request.method} ${request.url.queryParameters['id']}',
                );
              }
              if (request.method == 'DELETE') await deleted.future;
              return http.Response('[]', 200, request: request);
            }),
          ),
        ))!;
        agents.clientForTest = client;
        addTearDown(() async {
          agents.clientForTest = null;
          await client.dispose();
        });
        await menu();
        await tap('Pin');
        await menu();
        expect(find.text('Unpin'), findsOneWidget);
        await tap('Mute');
        await menu();
        expect(find.text('Unmute'), findsOneWidget);
        await tap('Delete');
        expect(find.widgetWithText(Dialog, 'Parent'), findsOneWidget);
        expect(find.text(deletionWarning), findsOneWidget);
        await tap('Cancel');
        expect(writes, ['PATCH in.("Parent")', 'PATCH in.("Parent")']);
        await menu();
        await tap('Delete');
        await tap('Delete');
        expect(writes.last, 'DELETE in.("Parent","Child")');
        expect(find.text('Parent'), findsNothing);
        expect(find.text('Child'), findsNothing);
        expect(find.byType(ChatScreen), findsNothing);
        deleted.complete();
        await tester.pumpAndSettle();
        expect(agents.chats.single.id, 'Other');
        expect(find.byType(ChatScreen), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets('chat closes before delete replies and reports a refusal', (
      tester,
    ) async {
      final s = S.forCode('en');
      final agents = Agents.instance
        ..signedInForTest = true
        ..loaded = true
        ..talksForTest = ((id) => TalkFeed.held(id, const []))
        ..chats = [
          Chat(
            id: 'starting',
            title: 'Starting chat',
            agent: 'codex',
            inChat: true,
            state: ChatState.asked,
            updatedAt: DateTime.now(),
          ),
        ];
      final reply = Completer<void>();
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            if (request.method == 'DELETE') {
              await reply.future;
              return http.Response(
                '{"message":"Refused"}',
                400,
                request: request,
              );
            }
            return http.Response('[]', 200, request: request);
          }),
        ),
      ))!;
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..signedInForTest = null
          ..loaded = false
          ..talksForTest = null
          ..chats = const [];
        await client.dispose();
      });
      await pump(tester, 'en', const AgentsScreen());
      await tester.tap(find.text('Starting chat'));
      await tester.pumpAndSettle();
      agents.clientForTest = client;
      await tester.tap(find.byTooltip(s.chatMore));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.chatDelete));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.delete));
      await tester.pumpAndSettle();
      expect(find.byType(ChatScreen), findsNothing);
      expect(find.text('Starting chat'), findsNothing);
      reply.complete();
      await tester.pumpAndSettle();
      expect(find.text('Starting chat'), findsOneWidget);
      expect(find.text(s.chatDeleteFailed), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('renames a chat from its header menu', (tester) async {
      const id = 'rename-chat';
      final row = <String, dynamic>{
        'id': id,
        'title': '',
        'prompt': '',
        'first_message_excerpt':
            'First message from the chat composer\nMore details',
        'agent': 'codex',
        'mode': 'chat',
        'state': 'ended',
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };
      final writes = <Map<String, dynamic>>[];
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            Object result = const [];
            if (request.url.pathSegments.last == 'chats') {
              if (request.method == 'PATCH') {
                expect(request.url.queryParameters['id'], 'eq.$id');
                final fields = jsonDecode(request.body) as Map<String, dynamic>;
                writes.add(fields);
                row.addAll(fields);
                result = row;
              } else {
                result = [row];
              }
            }
            return http.Response(
              jsonEncode(result),
              200,
              headers: {'content-type': 'application/json'},
              request: request,
            );
          }),
        ),
      ))!;
      final agents = Agents.instance
        ..clientForTest = client
        ..chats = [Chat.fromJson(row)];
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..chats = const [];
        await client.dispose();
      });

      final s = S.forCode('en');
      final dialog = find.byType(Dialog);
      final field = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      Future<void> openRename() async {
        await tester.tap(find.byTooltip(s.chatMore));
        await tester.pumpAndSettle();
        await tester.tap(find.text(s.chatRename));
        await tester.pumpAndSettle();
      }

      await pump(tester, 'en', const ChatScreen(chat: id));
      expect(find.text('First message from the chat composer'), findsOneWidget);
      await openRename();
      expect(
        tester.widget<TextField>(field).decoration!.hintText,
        'First message from the chat composer',
      );
      await tester.enterText(field, '  A shorter title  ');
      await tester.tap(find.text(s.save));
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(find.byType(ChatScreen), findsOneWidget);
      expect(find.text('A shorter title'), findsOneWidget);
      expect(writes, [
        {'title': 'A shorter title'},
      ]);

      await openRename();
      expect(
        tester.widget<TextField>(field).controller!.text,
        'A shorter title',
      );
      await tester.enterText(field, 'Discard this');
      await tester.tap(find.text(s.cancel));
      await tester.pumpAndSettle();
      expect(find.text('A shorter title'), findsOneWidget);
      expect(writes, hasLength(1));

      await openRename();
      await tester.enterText(field, ' ');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(find.text('First message from the chat composer'), findsOneWidget);
      expect(writes.last, {'title': ''});
      expect(writes, hasLength(2));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final (reduced, automatic) in [
      (false, false),
      (false, true),
      (true, false),
    ]) {
      final label = automatic ? 'A recording of Caldo from Settings' : 'Plan';
      final scenario = reduced ? 'reduced' : label;
      testWidgets('phone profile motion ($scenario)', (tester) async {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(disableAnimations: reduced);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        final now = DateTime.now();
        final agents = Agents.instance
          ..signedInForTest = true
          ..chats = [
            Chat(
              id: 'c',
              title: automatic ? '' : label,
              prompt: automatic ? label : '',
              projectName: 'Caldo',
              agent: 'codex',
              workerId: 'w',
              state: ChatState.finished,
              updatedAt: now,
              inChat: true,
            ),
          ]
          ..workers = [
            AgentWorker(
              id: 'w',
              name: 'Desk',
              seenAt: now,
              dirs: const [],
              agents: const [
                AgentKind(id: 'codex', label: 'Codex', settings: true),
              ],
            ),
          ]
          ..talksForTest = (id) => TalkFeed.held(id, const []);
        addTearDown(() {
          agents
            ..signedInForTest = null
            ..talksForTest = null
            ..chats = const [];
        });
        await pump(tester, 'en', const ChatScreen(chat: 'c'));
        final source = tester.getCenter(find.text(label));
        final profile = find.byType(ChatProfileScreen);
        final s = S.forCode('en');

        final name = find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              w.decoration?.semanticCounterText == s.chatTitle,
        );
        final info = find.byWidgetPredicate(
          (w) =>
              w is Text &&
              w.textSpan?.toPlainText().contains('Codex') == true &&
              w.style?.fontSize == 13.5,
        );
        final titleText = automatic
            ? find.descendant(of: name, matching: find.text(label))
            : find.descendant(of: name, matching: find.byType(EditableText));
        final header = find.byWidgetPredicate(
          (w) => w is Text && w.data == label && w.style?.fontSize == 16,
        );
        Finder flying(Finder part) =>
            find.descendant(of: find.byType(FittedBox), matching: part);
        final headerLayout = tester.getSize(header);
        Size? titleLayout;
        Size? infoLayout;

        void checkFlight({bool scrolled = false}) {
          final logo = find.byWidgetPredicate(
            (w) => w is ChatLogo && w.size > 36 && w.size < 88,
          );
          if (reduced || scrolled) {
            expect(logo, findsNothing);
            expect(flying(name), findsNothing);
            expect(flying(info), findsNothing);
            return;
          }
          // The painted bounds move, but the available line widths stay
          // those of the open profile, including its two-line hint.
          expect(tester.getSize(flying(header)), headerLayout);
          titleLayout ??= tester.getSize(titleText);
          infoLayout ??= tester.getSize(info);
          expect(tester.getSize(titleText), titleLayout);
          expect(tester.getSize(info), infoLayout);
          final title = tester.getRect(name);
          expect(title.center.dy, greaterThan(source.dy));
          expect(tester.getBottomLeft(logo).dy, lessThan(title.top));
          expect(
            tester.getTopLeft(info).dy,
            greaterThanOrEqualTo(title.bottom),
          );
        }

        final all = find.text(s.chatAllSettings);
        for (final button in [
          find.text(label),
          find.byTooltip(s.chatSettings),
          all,
        ]) {
          if (button == all) {
            await tester.tap(find.byIcon(Icons.expand_more_rounded));
            await tester.pumpAndSettle();
          }
          await tester.tap(button);
          await tester.pump();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 80));
          checkFlight();
          await tester.pump(const Duration(milliseconds: 80));
          checkFlight();
          await tester.pump(const Duration(milliseconds: 40));
          final landing = tester.getCenter(titleText);
          await tester.pumpAndSettle();
          if (!reduced) {
            expect(tester.getSize(titleText), titleLayout);
            expect(tester.getSize(info), infoLayout);
            expect(
              (tester.getCenter(titleText) - landing).distance,
              lessThan(1),
            );
          }
          expect(
            tester.widget<TextField>(name).controller!.text,
            automatic ? '' : label,
          );
          // A scrolled profile closes without bringing the hidden header back.
          final scrolled = button == all;
          if (scrolled) {
            await tester.drag(name, const Offset(0, -180));
            await tester.pumpAndSettle();
          }
          Navigator.of(tester.element(profile)).pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 80));
          checkFlight(scrolled: scrolled);
          await tester.pumpAndSettle();
          expect(tester.getCenter(find.text(label)), source);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('a right swipe on a message goes back', (tester) async {
      final now = DateTime.now();
      Chat chat(String id, String title, {String? parent}) => Chat(
        id: id,
        title: title,
        parentId: parent,
        agent: 'claude',
        workerId: 'desk',
        state: ChatState.idle,
        inChat: true,
        updatedAt: now,
      );
      final agents = Agents.instance
        ..signedInForTest = true
        ..workers = [
          AgentWorker(
            id: 'desk',
            name: 'Desk',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'claude', label: 'Claude')],
          ),
        ]
        ..chats = [chat('p', 'Parent'), chat('c', 'Child', parent: 'p')]
        ..talksForTest = ((id) => TalkFeed.held(id, [
          for (var i = 1; i <= 20; i++)
            ChatItem(
              id: '$i',
              seq: i,
              kind: 'text',
              body: {
                'text': i == 20 ? '```\n${'long line ' * 20}\n```' : 'Reply $i',
              },
              at: now,
            ),
        ]));
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..talksForTest = null
          ..chats = const [];
      });
      await pump(tester, 'en', const AgentsScreen());

      Future<void> open(String title) async {
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
      }

      String shownChat() =>
          tester.widget<ChatScreen>(find.byType(ChatScreen)).chat;

      double chatLeft() => tester.getTopLeft(find.byType(ChatScreen).last).dx;
      final list = find.byType(AgentsScreen);
      Finder replyMessage() =>
          find.textContaining(RegExp(r'^Reply \d+$')).hitTestable().first;

      Future<void> flickRight() async {
        // Replay the shortest flick that moved the page in the phone recording.
        final finger = await tester.startGesture(
          tester.getCenter(replyMessage()),
        );
        for (final (ms, delta) in const [
          (7, Offset.zero),
          (16, Offset.zero),
          (24, Offset.zero),
          (33, Offset(3.7, -0.2)),
          (41, Offset(8.4, -2.0)),
          (49, Offset(10.5, -3.3)),
        ]) {
          await finger.moveBy(delta, timeStamp: Duration(milliseconds: ms));
          await tester.pump(const Duration(milliseconds: 8));
        }
        await finger.up(timeStamp: const Duration(milliseconds: 57));
        await tester.pumpAndSettle();
      }

      Future<void> swipeRight(Finder previousPage) async {
        expect(
          tester.widget<TalkView>(find.byType(TalkView).last).replyAction,
          isNotNull,
        );
        final finger = await tester.startGesture(
          tester.getCenter(replyMessage()),
        );
        await finger.moveBy(const Offset(40, 0));
        await tester.pump();
        expect(chatLeft(), closeTo(40 - kTouchSlop, 0.1));
        expect(tester.getTopLeft(previousPage).dx, 0);
        await finger.moveBy(const Offset(100, 0));
        await tester.pump();
        const releasedAt = 140 - kTouchSlop;
        expect(chatLeft(), closeTo(releasedAt, 0.1));
        expect(tester.getTopLeft(previousPage).dx, 0);
        await finger.up();
        await tester.pump();
        expect(chatLeft(), closeTo(releasedAt, 0.1));
        await tester.pump(const Duration(milliseconds: 16));
        expect(chatLeft(), inExclusiveRange(releasedAt, releasedAt + 8));
        expect(tester.getTopLeft(previousPage).dx, 0);
        await tester.pump(const Duration(milliseconds: 120));
        expect(chatLeft(), inExclusiveRange(releasedAt + 8, 320));
        expect(tester.getTopLeft(previousPage).dx, 0);
        await tester.pumpAndSettle();
      }

      await open('Child');
      expect(shownChat(), 'c');
      final code = find.byWidgetPredicate(
        (widget) =>
            widget is SingleChildScrollView &&
            widget.scrollDirection == Axis.horizontal,
      );
      final codeScroll = tester.state<ScrollableState>(
        find.descendant(of: code, matching: find.byType(Scrollable)),
      );
      final codeEnd = codeScroll.position.maxScrollExtent;
      codeScroll.position.jumpTo(codeEnd);
      await tester.pumpAndSettle();
      await tester.dragFrom(tester.getCenter(code), const Offset(100, 0));
      await tester.pumpAndSettle();
      expect(codeScroll.position.pixels, lessThan(codeEnd));
      expect(shownChat(), 'c');

      final transcript = find.descendant(
        of: find.byType(TalkView),
        matching: find.byType(CustomScrollView),
      );
      final scroll = tester.widget<CustomScrollView>(transcript).controller!;
      final initialOffset = scroll.offset;
      await tester.dragFrom(const Offset(65, 320), const Offset(0, 170));
      await tester.pumpAndSettle();
      expect(scroll.offset, lessThan(initialOffset));

      const edge = Offset(1, 320);
      final short = await tester.startGesture(edge);
      await short.moveBy(
        const Offset(kTouchSlop - 1, 0),
        timeStamp: const Duration(milliseconds: 80),
      );
      await tester.pump();
      expect(chatLeft(), 0);
      await short.moveBy(
        const Offset(3, 0),
        timeStamp: const Duration(milliseconds: 96),
      );
      await tester.pump();
      expect(chatLeft(), closeTo(2, 0.1));
      await short.moveBy(
        const Offset(35 - kTouchSlop - 2, 0),
        timeStamp: const Duration(milliseconds: 144),
      );
      await tester.pump();
      const shortRelease = 35 - kTouchSlop;
      expect(chatLeft(), closeTo(shortRelease, 0.1));
      await short.up(timeStamp: const Duration(milliseconds: 152));
      await tester.pump();
      expect(chatLeft(), closeTo(shortRelease, 0.1));
      await tester.pump(const Duration(milliseconds: 60));
      expect(chatLeft(), inExclusiveRange(0, shortRelease));
      expect(tester.getTopLeft(list).dx, 0);
      await tester.pumpAndSettle();
      expect(chatLeft(), 0);
      await tester.dragFrom(const Offset(220, 320), const Offset(-140, 0));
      // The empty space beside the message also starts a reply. Clear it
      // so reopening with reduced motion starts without a composer quote.
      expect(agents.replyDraftOf('c').value?.text, startsWith('Reply '));
      agents.replyDraftOf('c').value = null;
      final returned = await tester.startGesture(edge);
      await returned.moveBy(const Offset(140, 0));
      await tester.pump();
      expect(chatLeft(), closeTo(140 - kTouchSlop, 0.1));
      await returned.moveBy(const Offset(-130, 0));
      await tester.pump();
      expect(chatLeft(), 0);
      await returned.up();
      await tester.pumpAndSettle();
      expect(chatLeft(), 0);

      await tester.enterText(find.byType(TextField), 'Still writing');
      await tester.pumpAndSettle();
      final keyboard = tester.testTextInput;
      expect(keyboard.isVisible, isTrue);
      final cancelled = await tester.startGesture(edge);
      await cancelled.moveBy(const Offset(140, 0));
      await tester.pumpAndSettle();
      expect(chatLeft(), closeTo(140 - kTouchSlop, 0.1));
      expect(keyboard.isVisible, isTrue);
      await cancelled.cancel();
      await tester.pumpAndSettle();
      expect(shownChat(), 'c');
      expect(chatLeft(), 0);
      expect(keyboard.isVisible, isTrue);
      expect(find.text('Still writing'), findsOneWidget);

      final committed = await tester.startGesture(edge);
      await committed.moveBy(const Offset(140, 0));
      await tester.pumpAndSettle();
      expect(keyboard.isVisible, isTrue);
      await committed.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(keyboard.isVisible, isFalse);
      await tester.pumpAndSettle();
      expect(find.byType(AgentsScreen), findsOneWidget);

      await open('Parent');
      await open('Child');
      expect(shownChat(), 'c');
      await swipeRight(
        find.byWidgetPredicate((w) => w is ChatScreen && w.chat == 'p'),
      );
      expect(shownChat(), 'p');
      await swipeRight(list);
      expect(find.byType(AgentsScreen), findsOneWidget);

      await open('Child');
      await flickRight();
      expect(list, findsOneWidget);
      expect(find.byType(ChatScreen), findsNothing);

      final dispatcher = tester.platformDispatcher;
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      await open('Child');
      final message = replyMessage();
      final center = tester.getCenter(message);
      final reply = await tester.startGesture(center);
      await reply.moveBy(const Offset(-90, 0));
      await tester.pump();
      expect(tester.getCenter(message), center);
      expect(find.byIcon(Icons.reply_rounded), findsNothing);
      await reply.up();
      await tester.pumpAndSettle();
      expect(shownChat(), 'c');
      expect(agents.replyDraftOf('c').value?.text, startsWith('Reply '));

      final reduced = await tester.startGesture(edge);
      await reduced.moveBy(const Offset(140, 0));
      await tester.pump();
      expect(chatLeft(), 0);
      await reduced.up();
      await tester.pumpAndSettle();
      expect(list, findsOneWidget);

      await open('Child');
      await flickRight();
      expect(list, findsOneWidget);
      expect(find.byType(ChatScreen), findsNothing);
    });

    testWidgets('reactions can be set, replaced and removed from messages', (
      tester,
    ) async {
      const id = 'chat-reactions';
      final now = DateTime.now().toIso8601String();
      final chat = {
        'id': id,
        'title': 'Reactions chat',
        'agent': 'codex',
        'mode': 'chat',
        'state': 'finished',
        'updated_at': now,
      };
      final rows = [
        {
          'id': 'reply',
          'seq': 2,
          'kind': 'text',
          'body': {'text': 'Agent reply'},
          'at': now,
          'reaction': null,
          'reaction_version': 0,
        },
        {
          'id': 'u1',
          'seq': 1,
          'kind': 'user',
          'body': {'text': 'Sent message'},
          'at': now,
          'reaction': null,
          'reaction_version': 0,
        },
        {
          'id': 'legacy',
          'seq': 0,
          'kind': 'text',
          'body': {'text': 'Legacy reply'},
          'at': now,
        },
      ];
      final writes = <(String, String?)>[];
      var fail = false;
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            final table = request.url.pathSegments.last;
            if (table == 'chat_items' && request.method == 'PATCH') {
              final query = request.url.queryParameters;
              expect(query['chat_id'], 'eq.$id');
              final row = rows.singleWhere(
                (row) => 'eq.${row['id']}' == query['id'],
              );
              final body = jsonDecode(request.body) as Map;
              expect(body.keys, ['reaction']);
              final emoji = body['reaction'] as String?;
              if (fail) {
                return http.Response(
                  '{"message":"Unavailable"}',
                  503,
                  request: request,
                );
              }
              writes.add((row['id'] as String, emoji));
              row['reaction'] = emoji;
              row['reaction_version'] = (row['reaction_version'] as int) + 1;
              return http.Response(
                jsonEncode({
                  'reaction': emoji,
                  'reaction_version': row['reaction_version'],
                }),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
                request: request,
              );
            }
            return http.Response(
              jsonEncode(switch (table) {
                'chat_items' => rows,
                'chats' => [chat],
                _ => [],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
              request: request,
            );
          }),
        ),
      ))!;
      final agents = Agents.instance
        ..chats = [Chat.fromJson(chat)]
        ..signedInForTest = true
        ..clientForTest = client;
      addTearDown(() async {
        agents
          ..chats = const []
          ..signedInForTest = null
          ..clientForTest = null;
        await client.dispose();
      });

      final s = S.forCode('en');
      final chip = find.byTooltip(s.chatReaction);
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
      }

      Future<void> pick(String emoji) => tap(
        find.ancestor(
          of: find.text(emoji),
          matching: find.byWidgetPredicate(
            (w) => w is IconButton && w.isSelected != null,
          ),
        ),
      );

      Future<void> open() async {
        await pump(tester, 'en', const ChatScreen(chat: id));
        await tester.runAsync(() async {
          for (
            var i = 0;
            i < 10 && find.text('Agent reply').evaluate().isEmpty;
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
        });
        expect(find.byType(TalkView), findsOneWidget);
        expect(
          tester.widget<TalkView>(find.byType(TalkView)).feed.items,
          hasLength(3),
        );
      }

      await open();
      await tap(find.text('Legacy reply'));
      expect(find.text('👍'), findsNothing);
      expect(find.text(s.chatCopy), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      await tap(find.text('Agent reply'));
      await pick('👍');
      expect(chip, findsOneWidget);
      await tap(chip);
      await pick('❤️');
      expect(
        find.descendant(of: chip, matching: find.text('❤️')),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await open();
      expect(
        find.descendant(of: chip, matching: find.text('❤️')),
        findsOneWidget,
      );
      await tap(chip);
      await pick('❤️');
      expect(chip, findsNothing);

      await tester.tap(
        find.text('Sent message'),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text(s.chatCopy), findsOneWidget);
      await pick('🎉');
      expect(chip, findsOneWidget);
      expect(writes, [
        ('reply', '👍'),
        ('reply', '❤️'),
        ('reply', null),
        ('u1', '🎉'),
      ]);

      fail = true;
      await tap(chip);
      await pick('👎');
      expect(find.text(s.chatReactionFailed), findsOneWidget);
      expect(
        find.descendant(of: chip, matching: find.text('🎉')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a saved Codex duplicate shows one weekly limit', (
      tester,
    ) async {
      final usage = ChatUsage.of({
        'limits': [
          limitRow('primary', 0.42, minutes: 10080),
          limitRow('secondary', 0.3, minutes: 10080),
        ],
      })!;
      final s = S.forCode('en');
      await pump(tester, 'en', Scaffold(body: AccountLimits(usage: usage)));
      expect(find.text(s.usageWeekly), findsOneWidget);
      expect(find.text('42%'), findsOneWidget);
      expect(limitsLine(s, usage), '${s.usageWeekShort} 42%');
    });

    testWidgets('Manage opens Projects and Roles before the first worker', (
      tester,
    ) async {
      final s = S.forCode('en');
      final agents = Agents.instance
        ..signedInForTest = true
        ..loaded = true;
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..loaded = false;
      });
      await pump(tester, 'en', const AgentsScreen());
      expect(find.byTooltip(s.agentAccounts), findsNothing);

      for (final (label, screen) in [
        (s.agentProjects, ProjectsScreen),
        (s.agentRoles, RolesScreen),
      ]) {
        await tester.tap(find.byTooltip(s.manageAgents));
        await tester.pumpAndSettle();
        expect(find.byIcon(AgentIcons.projects), findsOneWidget);
        expect(find.byIcon(AgentIcons.roles), findsOneWidget);
        expect(find.text(s.agentAccounts), findsNothing);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(find.byType(screen), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text(label), findsNothing);
      }
    });

    testWidgets(
      'a narrow Linux chat list keeps Accounts between Search and Manage',
      (tester) async {
        final s = S.forCode('en');
        final agents = Agents.instance
          ..signedInForTest = true
          ..loaded = true
          ..workers = [
            AgentWorker(
              id: 'desk',
              name: 'Desk',
              seenAt: DateTime.now(),
              dirs: const [],
              agents: const [AgentKind(id: 'codex', label: 'Codex')],
            ),
          ];
        addTearDown(() {
          agents
            ..signedInForTest = null
            ..loaded = false;
        });
        await pump(tester, 'en', const AgentsScreen(), wide: true);
        expect(find.byIcon(Icons.more_vert_rounded), findsOneWidget);
        expect(find.text(s.manageAgents), findsNothing);
        final add = find.byTooltip(s.newChat);
        final top = tester.getCenter(add).dy;
        await tester.drag(find.byKey(agentsDividerKey), const Offset(-300, 0));
        await tester.pumpAndSettle();
        final manage = find.byTooltip(s.manageAgents);
        final search = find.byTooltip(s.searchChats).hitTestable();
        final accounts = find.byTooltip(s.agentAccounts).hitTestable();
        expect(tester.getCenter(search).dy, top);
        expect(tester.getCenter(accounts).dy, top);
        expect(
          tester.getCenter(search).dx,
          lessThan(tester.getCenter(accounts).dx),
        );
        expect(
          tester.getCenter(accounts).dx,
          lessThan(tester.getCenter(manage).dx),
        );
        expect(
          tester.getTopLeft(search).dx -
              tester.getTopLeft(find.text(s.agents)).dx,
          greaterThanOrEqualTo(64),
        );
        expect(tester.getCenter(manage).dy, top);
        expect(tester.getCenter(add).dy, top);
        await tester.tap(manage);
        await tester.pumpAndSettle();
        expect(find.text(s.agentProjects), findsOneWidget);
        expect(find.text(s.agentAccounts), findsNothing);
        expect(find.text(s.agentRoles), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text(s.agentRoles), findsNothing);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    for (final wide in [false, true]) {
      testWidgets(
        'message search opens the exact hit and keeps the query (wide $wide)',
        (tester) async {
          final s = S.forCode('en');
          final chat = {
            'id': 'match',
            'agent': 'codex',
            'mode': 'chat',
            'state': 'ended',
            'title': 'Groceries',
            'updated_at': '2026-11-25T10:00:00Z',
          };
          final items = [
            for (var i = 0; i < 80; i++)
              ChatItem(
                id: 'm$i',
                seq: i,
                kind: i.isEven ? 'user' : 'text',
                body: {'text': i == 12 ? 'Remember Lemons' : 'Message $i'},
              ),
          ];
          final client = (await tester.runAsync(
            () async => SupabaseClient(
              'https://example.invalid',
              'anon',
              authOptions: const AuthClientOptions(autoRefreshToken: false),
              realtimeClientOptions: RealtimeClientOptions(
                transport: (_, _) => throw StateError('Realtime unavailable'),
                disconnectOnEmptyChannelsAfter: Duration.zero,
              ),
              httpClient: MockClient((request) async {
                final query = request.url.queryParameters;
                return http.Response(
                  jsonEncode(switch (request.url.pathSegments.last) {
                    'chat_items' when query['body->>text'] != null => [
                      {
                        'id': 'm12',
                        'seq': 12,
                        'kind': 'user',
                        'body': items[12].body,
                        'chats': chat,
                        'at': '2026-11-25T10:00:00Z',
                      },
                    ],
                    'chats' => [chat],
                    _ => [],
                  }),
                  200,
                  request: request,
                  headers: {'content-type': 'application/json'},
                );
              }),
            ),
          ))!;
          final agents = Agents.instance
            ..loaded = true
            ..signedInForTest = true
            ..chats = [Chat.fromJson(chat)]
            ..talksForTest = (id) => TalkFeed.held(id, items);
          addTearDown(() async {
            agents
              ..loaded = false
              ..clientForTest = null
              ..signedInForTest = null
              ..talksForTest = null
              ..chats = const [];
            await client.dispose();
          });
          await pump(tester, 'en', const AgentsScreen(), wide: wide);
          agents.clientForTest = client;
          await tester.tap(find.byTooltip(s.searchChats));
          await tester.pumpAndSettle();
          final field = find.widgetWithText(TextField, s.searchChats);
          await tester.enterText(field, 'leMON');
          await tester.pumpAndSettle();
          expect(find.text(s.messageResults), findsOneWidget);
          await tester.tap(
            find.text('Remember Lemons', findRichText: true).first,
          );
          await tester.pumpAndSettle();
          expect(
            tester.widget<ChatScreen>(find.byType(ChatScreen)).paneRoot,
            wide,
          );
          final target = find.byKey(const ValueKey('m12')).first;
          expect(tester.getTopLeft(target).dy, inInclusiveRange(0, 250));
          expect(find.byKey(const ValueKey('m79')), findsNothing);
          if (!wide) {
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
          }
          expect(tester.widget<TextField>(field).controller!.text, 'leMON');
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant.only(
          wide ? TargetPlatform.linux : TargetPlatform.android,
        ),
      );
    }

    testWidgets(
      'chat search includes folded matches and keeps project and selection scoped',
      (tester) async {
        final s = S.forCode('en');
        SharedPreferences.setMockInitialValues({
          'agentsFolded': <String>['parent'],
        });
        Chat chat(
          String id,
          String title, {
          String? parent,
          String project = 'work',
        }) => Chat(
          id: id,
          title: title,
          firstMessageExcerpt: 'Repair the widget',
          agent: 'codex',
          parentId: parent,
          projectId: project,
          updatedAt: DateTime(2026),
          state: ChatState.ended,
        );
        final agents = Agents.instance
          ..signedInForTest = true
          ..loaded = true
          ..projects = const [AgentProject(id: 'work', name: 'Work')]
          ..chats = [
            chat('parent', 'Project plan'),
            chat('child', '', parent: 'parent'),
            chat('other', 'Another widget', project: 'home'),
            chat('third', 'Widget design'),
          ];
        addTearDown(() {
          agents
            ..signedInForTest = null
            ..loaded = false
            ..chats = const [];
        });
        await pump(tester, 'en', const AgentsScreen());
        await tester.pumpAndSettle();
        final child = find.text('Repair the widget');
        expect(child, findsNothing);
        await tester.tap(find.byTooltip(s.searchChats));
        await tester.pumpAndSettle();
        final field = find.widgetWithText(TextField, s.searchChats);
        expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
        await tester.enterText(field, '  WIDGet ');
        await tester.pumpAndSettle();
        expect(child, findsOneWidget);
        expect(find.text('Project plan'), findsNothing);
        expect(find.text('Another widget'), findsOneWidget);
        await tester.tap(find.text('Work'));
        await tester.pumpAndSettle();
        expect(find.text('Another widget'), findsNothing);
        await tester.longPress(child);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip(s.chatSelectAll));
        await tester.pumpAndSettle();
        expect(find.text(s.selectedCount(2)), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(child, findsOneWidget);
        await tester.enterText(field, 'missing');
        await tester.pumpAndSettle();
        expect(find.text(s.nothingFound), findsOneWidget);
        await tester.tap(find.byTooltip(s.clear));
        await tester.pumpAndSettle();
        expect(child, findsNothing);
        expect(find.text('Project plan'), findsOneWidget);
        await tester.enterText(field, 'child');
        await tester.pumpAndSettle();
        expect(child, findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(field, findsNothing);
        expect(child, findsNothing);
        expect(find.text('Another widget'), findsNothing);
        expect(Selection.anyActive, isFalse);
      },
    );

    testWidgets('lends the tab bar its plus for a new chat', (tester) async {
      final s = S.forCode('en');
      final now = DateTime.now();
      Agents.instance
        ..signedInForTest = true
        ..workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'claude', label: 'Claude')],
          ),
        ]
        ..chats = [
          Chat(
            id: 'a',
            workerId: 'w',
            agent: 'claude',
            title: 'Alpha',
            state: ChatState.ended,
            updatedAt: now,
          ),
        ];
      addTearDown(() {
        Agents.instance
          ..signedInForTest = null
          ..workers = const []
          ..chats = const [];
      });
      final foot = BarFoot();
      await pump(
        tester,
        'en',
        BarRoom(height: BarRoom.room, foot: foot, child: const AgentsScreen()),
      );
      // The bar's plus, not one at the head's end.
      expect(find.byTooltip(s.newChat), findsNothing);
      expect(foot.open, isNotNull);
      foot.open!();
      await tester.pumpAndSettle();
      expect(find.byType(NewChatScreen), findsOneWidget);
      Navigator.of(tester.element(find.byType(NewChatScreen))).pop();
      await tester.pumpAndSettle();

      // Gone while chats are picked out, back once they are put down.
      await tester.longPress(find.text('Alpha'));
      await tester.pump();
      expect(foot.open, isNull);
      expect(find.byTooltip(s.manageAgents), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(foot.open, isNotNull);

      await tester.pumpWidget(const SizedBox());
      foot.dispose();
    });

    testWidgets('subchat lines repaint when their colour changes', (
      tester,
    ) async {
      final now = DateTime.now();
      final agents = Agents.instance;
      agents
        ..signedInForTest = true
        ..workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'claude', label: 'Claude')],
          ),
        ]
        ..chats = [
          Chat(
            id: 'parent',
            workerId: 'w',
            agent: 'claude',
            title: 'Parent chat',
            state: ChatState.finished,
            updatedAt: now,
            projectColour: 'orange',
          ),
          Chat(
            id: 'child',
            workerId: 'w',
            agent: 'claude',
            title: 'Child chat',
            state: ChatState.finished,
            updatedAt: now,
            parentId: 'parent',
          ),
        ];
      final settings = SettingsProvider();
      addTearDown(() {
        settings.dispose();
        Look.current = Look.defaults;
        agents
          ..signedInForTest = null
          ..workers = const []
          ..chats = const [];
      });
      await pump(
        tester,
        'en',
        ChangeNotifierProvider.value(
          value: settings,
          child: const AgentsScreen(),
        ),
      );
      final line = find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == S.forCode('en').subchats &&
            widget.child is CustomPaint,
      );
      expect(line, findsOneWidget);
      final project = ListStyle.byId('orange').color.withValues(alpha: 0.7);
      expect(line, paints..path(color: project));

      const custom = Color(0xFF3366CC);
      final look = Look.defaults.withColour(
        Surface.subchatLines,
        Brightness.dark,
        custom,
      );
      await tester.runAsync(() => settings.update(look: look));
      await tester.pump();
      expect(line, paints..path(color: custom));

      await tester.runAsync(() => settings.update(look: Look.defaults));
      await tester.pump();
      expect(line, paints..path(color: project));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('chat rows keep their height when usage appears', (
      tester,
    ) async {
      final now = DateTime.now();
      Chat chat(String id, String title, ChatState state, {ChatUsage? usage}) =>
          Chat(
            id: id,
            workerId: 'w',
            agent: 'claude',
            title: title,
            state: state,
            updatedAt: now,
            usage: usage,
          );
      final agents = Agents.instance;
      agents
        ..signedInForTest = true
        ..workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'claude', label: 'Claude')],
          ),
        ]
        ..chats = [
          chat('held', 'Held chat', ChatState.waiting),
          chat(
            'started',
            'Started chat',
            ChatState.finished,
            usage: const ChatUsage(context: 2000, window: 10000),
          ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..chats = const [];
      });

      await pump(tester, 'en', const AgentsScreen());
      double height(String title) => tester
          .getSize(
            find.ancestor(of: find.text(title), matching: find.byType(InkWell)),
          )
          .height;
      expect(height('Held chat'), height('Started chat'));
      expect(
        find.text(S.forCode('en').usageContextShort('20%')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('counts each chat\'s unread messages under its time', (
      tester,
    ) async {
      final now = DateTime.now();
      Chat chat(String id, String title) => Chat(
        id: id,
        workerId: 'w',
        agent: 'claude',
        title: title,
        state: ChatState.finished,
        updatedAt: now,
      );
      Agents.instance
        ..signedInForTest = true
        ..workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'claude', label: 'Claude')],
          ),
        ]
        ..chats = [chat('a', 'Alpha'), chat('b', 'Beta')];
      Agents.instance.unread.set('a', 3);
      addTearDown(() {
        Agents.instance
          ..signedInForTest = null
          ..chats = const [];
        Agents.instance.unread.set('a', 0);
      });
      await pump(tester, 'en', const AgentsScreen());
      final badge = find.text('3');
      expect(badge, findsOneWidget);
      // On the right, under the time.
      final time = find.text(Dates.time(now)).first;
      expect(
        tester.getCenter(badge).dy,
        greaterThan(tester.getBottomLeft(time).dy),
      );
      expect(
        (tester.getTopRight(badge).dx - tester.getTopRight(time).dx).abs(),
        lessThan(12),
      );
      // None on a chat read through.
      final beta = find.ancestor(
        of: find.text('Beta'),
        matching: find.byType(InkWell),
      );
      expect(find.descendant(of: beta, matching: find.text('0')), findsNothing);
      final otherRow = tester.widget(beta);
      final alpha = find.ancestor(
        of: find.text('Alpha'),
        matching: find.byType(InkWell),
      );
      final alphaHeight = tester.getSize(alpha).height;
      final betaTop = tester.getTopLeft(beta).dy;
      Agents.instance.unread.set('a', 7);
      await tester.pumpAndSettle();
      expect(find.text('7'), findsOneWidget);
      expect(tester.widget(beta), same(otherRow));

      Agents.instance.unread.set('a', 0);
      await tester.pumpAndSettle();
      expect(find.text('7'), findsNothing);
      expect(tester.getSize(alpha).height, alphaHeight);
      expect(tester.getTopLeft(beta).dy, betaTop);

      await tester.pumpWidget(const SizedBox());
    });

    for (final dark in [false, true]) {
      testWidgets('shows project color in ${dark ? 'dark' : 'light'} mode', (
        tester,
      ) async {
        final agents = Agents.instance;
        final now = DateTime.now();
        const colour = 'teal';
        const trackColour = Color(0xCC233F60);
        final brightness = dark ? Brightness.dark : Brightness.light;
        final previousLook = Look.current;
        Look.current = Look.defaults
            .withColour(Surface.islands, brightness, trackColour)
            .withColour(Surface.chatIslands, brightness, Colors.orange);
        addTearDown(() => Look.current = previousLook);
        agents
          ..signedInForTest = true
          ..workers = [
            AgentWorker(
              id: 'worker',
              name: 'Desk',
              home: '/home/someone',
              seenAt: now,
              dirs: const [],
              agents: const [AgentKind(id: 'shell', label: 'Shell')],
            ),
          ]
          ..projects = const [
            AgentProject(id: 'caldo', name: 'Caldo', colour: colour),
          ]
          ..chats = [
            Chat(
              id: 'a',
              title: 'Grouped chat',
              agent: 'shell',
              state: ChatState.ended,
              updatedAt: now,
              projectId: 'caldo',
            ),
            Chat(
              id: 'b',
              title: 'Ungrouped chat',
              agent: 'shell',
              state: ChatState.ended,
              updatedAt: now,
            ),
          ];
        addTearDown(() {
          agents
            ..signedInForTest = null
            ..chats = const [];
        });

        final accent = AppAccent.presets.first;
        await pump(
          tester,
          'en',
          const AgentsScreen(),
          theme: dark ? AppTheme.dark(accent) : AppTheme.light(accent),
        );
        final grouped = find.text('Grouped chat');
        final ungrouped = find.text('Ungrouped chat');
        Color? background(Finder title) => tester
            .element(title)
            .findAncestorWidgetOfExactType<Material>()!
            .color;

        final palette = AppTheme.of(tester.element(grouped));
        // Rows on the ground, as a messenger lists its chats, not cards.
        expect(background(grouped), Colors.transparent);
        expect(background(ungrouped), Colors.transparent);
        final projectColour = ListStyle.byId(colour).color;
        final status = tester.widget<Text>(find.textContaining('Caldo · '));
        final spans = (status.textSpan! as TextSpan).children!;
        // Its project in the project's colour, its state, what runs it.
        expect(spans, hasLength(3));
        final project = spans.first as TextSpan;
        expect(project.text, 'Caldo · ');
        expect(
          project.style?.color,
          Color.lerp(projectColour, palette.text, 0.35),
        );
        // No bar beside it any more: the name carries the colour.
        expect(find.byKey(const ValueKey('projectBar')), findsNothing);
        // A tab for each project under the title, the chats listed lit.
        expect(find.text('All projects'), findsOneWidget);
        final track = find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.islands,
        );
        expect(
          SurfaceBox.drawnOf(tester.element(track), Surface.islands).colour,
          trackColour,
        );

        double timeRight(Finder title) => tester
            .getTopRight(
              find.descendant(
                of: find.ancestor(of: title, matching: find.byType(InkWell)),
                matching: find.text(Dates.time(now)),
              ),
            )
            .dx;
        // Times line up whether a chat has a project or not.
        expect(timeRight(grouped), timeRight(ungrouped));

        // A project's tab lists its chats alone, All every one again.
        await tester.tap(find.text('Caldo'));
        await tester.pump();
        expect(ungrouped, findsNothing);
        await tester.tap(find.text('All projects'));
        await tester.pump();
        expect(ungrouped, findsOneWidget);

        await tester.longPress(grouped);
        await tester.pump();
        // Picked, a row keeps its colour: only its logo is marked.
        expect(background(grouped), Colors.transparent);
        expect(background(ungrouped), Colors.transparent);
      });
    }

    testWidgets('names the computer only when there are two', (tester) async {
      final agents = Agents.instance;
      final now = DateTime.now();
      AgentWorker worker(String id, String name) => AgentWorker(
        id: id,
        name: name,
        home: '/home/someone',
        seenAt: now,
        dirs: const [],
        agents: const [AgentKind(id: 'shell', label: 'Shell')],
      );
      agents
        ..signedInForTest = true
        ..workers = [worker('w', 'Desk')]
        ..chats = [
          Chat(
            id: 'a',
            title: 'A chat',
            agent: 'shell',
            workerId: 'w',
            state: ChatState.ended,
            updatedAt: now,
          ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..workers = const []
          ..chats = const [];
      });
      await pump(tester, 'en', const AgentsScreen());
      expect(find.text('Finished · Shell'), findsOneWidget);

      agents.workers = [worker('w', 'Desk'), worker('v', 'Laptop')];
      await pump(tester, 'en', const AgentsScreen());
      expect(find.text('Finished · Shell · Desk'), findsOneWidget);
    });

    testWidgets('prepares a live shell only while visible', (tester) async {
      final agents = Agents.instance;
      final wasLoaded = agents.loaded;
      final now = DateTime.now().toUtc().toIso8601String();
      final client = (await tester.runAsync(() async {
        final db = SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            disconnectOnEmptyChannelsAfter: Duration.zero,
            transport: (_, _) => throw StateError('Realtime unavailable'),
          ),
          httpClient: MockClient((request) async {
            if (request.url.pathSegments.last == 'chat_list_head') {
              return http.Response(
                '{"code":"PGRST202","message":"Missing RPC"}',
                404,
                request: request,
              );
            }
            final rows = switch (request.url.pathSegments.last) {
              'workers' => [
                {'id': 'desk', 'name': 'Desk', 'seen_at': now},
              ],
              'chats' => [
                {
                  'id': 'ready-shell',
                  'agent': 'shell',
                  'mode': 'terminal',
                  'state': 'running',
                  'worker_id': 'desk',
                  'updated_at': now,
                },
              ],
              _ => const [],
            };
            return http.Response(jsonEncode(rows), 200, request: request);
          }),
        );
        await db.auth.recoverSession(
          jsonEncode({
            'access_token': 'token',
            'token_type': 'bearer',
            'user': {'id': 'me'},
          }),
        );
        return db;
      }))!;
      final shown = ValueNotifier(true);
      agents.clientForTest = client;
      addTearDown(() async {
        agents.clientForTest = null;
        await agents.load();
        agents.loaded = wasLoaded;
        shown.dispose();
        await client.dispose();
      });
      await pump(tester, 'en', AgentsScreen(shown: shown));
      await tester.pump();
      expect(agents.lineJoined('ready-shell'), isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(agents.lineJoined('ready-shell'), isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(agents.lineJoined('ready-shell'), isTrue);
      shown.value = false;
      await tester.pump();
      expect(agents.lineJoined('ready-shell'), isNull);
      shown.value = true;
      await tester.pump();
      await tester.pump();
      expect(agents.lineJoined('ready-shell'), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(agents.lineJoined('ready-shell'), isNull);
    });

    testWidgets('checks a stale heartbeat before showing a chat as offline', (
      tester,
    ) async {
      final agents = Agents.instance;
      final wasLoaded = agents.loaded;
      final now = DateTime.now();
      final heartbeat = Completer<DateTime>();
      const id = 'worker';
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            final rows = switch (request.url.pathSegments.last) {
              'workers' => [
                {
                  'id': id,
                  'name': 'Desk',
                  'seen_at': (await heartbeat.future).toIso8601String(),
                  'agents': [
                    {'id': 'shell', 'label': 'Shell'},
                  ],
                },
              ],
              'chats' => [
                {
                  'id': 'chat',
                  'title': 'Working chat',
                  'agent': 'shell',
                  'state': 'running',
                  'worker_id': id,
                  'updated_at': now.toIso8601String(),
                },
              ],
              _ => const [],
            };
            return http.Response(jsonEncode(rows), 200, request: request);
          }),
        ),
      ))!;
      agents
        ..clientForTest = client
        ..loaded = true
        ..workers = [
          AgentWorker(
            id: id,
            name: 'Desk',
            agents: const [],
            dirs: const [],
            seenAt: now.subtract(const Duration(minutes: 5)),
          ),
        ]
        ..chats = [
          Chat(
            id: 'chat',
            title: 'Working chat',
            agent: 'shell',
            state: ChatState.running,
            workerId: id,
            updatedAt: now,
          ),
        ];
      final shown = ValueNotifier(false);
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..loaded = wasLoaded
          ..chats = const [];
        shown.dispose();
        await client.dispose();
      });

      final loading = agents.load(recheckWorkers: true);
      await pump(tester, 'en', AgentsScreen(shown: shown));
      expect(find.text('Working chat'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byIcon(Icons.cloud_off_rounded), findsNothing);
      expect(find.textContaining('Offline'), findsNothing);

      heartbeat.complete(now);
      await loading;
      await tester.pump();
      expect(agents.error, isNull);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Working · Shell'), findsOneWidget);
    });

    testWidgets("a chat whose computer stopped answering says so", (
      tester,
    ) async {
      final agents = Agents.instance;
      final now = DateTime.now();
      AgentWorker desk(DateTime seen) => AgentWorker(
        id: 'worker',
        name: 'Desk',
        seenAt: seen,
        dirs: const [],
        agents: const [AgentKind(id: 'shell', label: 'Shell')],
      );
      agents
        ..signedInForTest = true
        ..workers = [desk(now.subtract(const Duration(minutes: 5)))]
        ..chats = [
          Chat(
            id: 'away-chat',
            title: 'Left working',
            agent: 'shell',
            workerId: 'worker',
            state: ChatState.running,
            updatedAt: now,
          ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..chats = const [];
      });

      await pump(tester, 'en', const AgentsScreen());
      expect(find.text('Waiting · Shell'), findsOneWidget);
      expect(find.byIcon(Icons.cloud_off_rounded), findsOneWidget);

      await pump(tester, 'en', const ChatScreen(chat: 'away-chat'));
      expect(find.text('Waiting · Shell'), findsOneWidget);
      expect(
        find.textContaining('Desk has been offline since'),
        findsOneWidget,
      );

      // Back, it says how the chat stands again.
      agents
        ..workers = [desk(now)]
        ..load();
      await tester.pump();
      expect(find.text('Working · Shell'), findsOneWidget);
      expect(find.textContaining('has been offline'), findsNothing);
    });

    testWidgets(
      'an unavailable chat retries by ID without showing a terminal',
      (tester) async {
        const id = 'outside-list';
        var reads = 0;
        final client = (await tester.runAsync(
          () async => SupabaseClient(
            'https://example.invalid',
            'anon',
            authOptions: const AuthClientOptions(autoRefreshToken: false),
            realtimeClientOptions: RealtimeClientOptions(
              transport: (_, _) => throw StateError('Realtime unavailable'),
            ),
            httpClient: MockClient((request) async {
              final url = request.url;
              if (url.path == '/rest/v1/chats' &&
                  url.queryParameters['id']?.contains(id) == true) {
                if (++reads == 1) {
                  return http.Response(
                    '{"message":"Offline"}',
                    400,
                    request: request,
                  );
                }
                return http.Response(
                  jsonEncode([
                    {
                      'id': id,
                      'title': 'Recovered chat',
                      'agent': 'claude',
                      'mode': 'chat',
                      'state': 'finished',
                      'worker_id': 'worker',
                      'updated_at': DateTime.now().toIso8601String(),
                    },
                  ]),
                  200,
                  request: request,
                );
              }
              return http.Response('[]', 200, request: request);
            }),
          ),
        ))!;
        final agents = Agents.instance
          ..clientForTest = client
          ..talksForTest = ((id) => TalkFeed.held(id, const []))
          ..chats = const [];
        addTearDown(() async {
          agents
            ..clientForTest = null
            ..talksForTest = null
            ..chats = const [];
          await client.dispose();
        });

        await pump(tester, 'en', const ChatScreen(chat: id));
        expect(reads, 1);
        expect(find.byType(TerminalView), findsNothing);
        expect(find.text('Chat unavailable'), findsOneWidget);
        expect(find.byTooltip('Back'), findsOneWidget);
        await tester.tap(find.text('Try again'));
        await tester.pumpAndSettle();
        expect(reads, 2);
        expect(find.byType(TalkView), findsOneWidget);
        expect(find.byType(ChatComposer), findsOneWidget);
        expect(find.text('Chat unavailable'), findsNothing);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(client.realtime.disconnect);
      },
    );

    testWidgets('fetched history waits for the chat to finish sliding in', (
      tester,
    ) async {
      final previous = Look.current;
      Look.current = LookPreset.builtIn
          .singleWhere((p) => p.name == 'Midnight Glass')
          .look;
      addTearDown(() => Look.current = previous);
      final now = DateTime.now();
      final row = {
        'id': 'sliding-chat',
        'title': 'Sliding chat',
        'agent': 'claude',
        'mode': 'chat',
        'state': 'finished',
        'worker_id': 'worker',
        'updated_at': now.toIso8601String(),
      };
      var requestedHistory = false;
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
          ),
          httpClient: MockClient((request) async {
            final table = request.url.pathSegments.last;
            if (table == 'chat_items') requestedHistory = true;
            final rows = switch (table) {
              'chats' => [row],
              'chat_items' => [
                {
                  'id': 'tool',
                  'seq': 2,
                  'kind': 'tool',
                  'body': {'name': 'Shell', 'done': false},
                },
                {
                  'id': 'old',
                  'seq': 1,
                  'kind': 'text',
                  'body': {'text': 'Fetched reply'},
                },
                {
                  'id': 'edited-reply',
                  'seq': 0,
                  'kind': 'text',
                  'body': {'text': 'Earlier reply'},
                  'reaction': '👍',
                  'reaction_version': 1,
                },
              ],
              _ => const [],
            };
            return http.Response(
              jsonEncode(rows),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
              request: request,
            );
          }),
        ),
      ))!;
      final agents = Agents.instance
        ..clientForTest = client
        ..chats = [Chat.fromJson(row)];
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..chats = const [];
        await client.dispose();
      });

      await pump(
        tester,
        'en',
        Builder(
          builder: (context) => TextButton(
            onPressed: () => openChat(context, 'sliding-chat'),
            child: const Text('Open chat'),
          ),
        ),
      );
      await tester.tap(find.text('Open chat'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.descendant(
          of: find.byType(ChatScreen),
          matching: find.byType(SnapshotWidget),
        ),
        findsNothing,
      );
      expect(requestedHistory, isTrue);
      expect(find.text('Fetched reply'), findsNothing);
      final talk = tester.widget<TalkView>(find.byType(TalkView));
      talk.feed
        ..said('Local message', 'local')
        ..hearItem({
          'id': 'tool',
          'seq': 2,
          'kind': 'tool',
          'body': {'name': 'Shell', 'done': true, 'output': 'Finished'},
        })
        ..hearItem({
          'id': 'edited-reply',
          'seq': 0,
          'kind': 'text',
          'body': {'text': 'New version of the reply'},
        });
      await tester.pump();
      expect(find.text('Local message'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      expect(
        talk.feed.items.map((item) => item.text),
        contains('Fetched reply'),
      );
      expect(find.text('Fetched reply'), findsOneWidget);
      final tool = talk.feed.items.singleWhere((item) => item.id == 'tool');
      final reply = talk.feed.items.singleWhere(
        (item) => item.id == 'edited-reply',
      );
      expect(reply.text, 'New version of the reply');
      expect(reply.reaction?.emoji, '👍');
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(client.realtime.disconnect);
      expect(tool.body, {'name': 'Shell', 'done': true, 'output': 'Finished'});
    });

    final messageBarSurface = find.byWidgetPredicate(
      (w) => w is SurfaceBox && w.surface == Surface.messageBar,
    );
    final messageBarFilters = find.descendant(
      of: messageBarSurface,
      matching: find.byType(BackdropFilter),
    );

    testWidgets('the chat fades behind its floating islands and message field', (
      tester,
    ) async {
      const insets = FakeViewPadding(top: 90, bottom: 72);
      tester.view.viewPadding = insets;
      tester.view.padding = insets;
      const ground = Color(0xFF1B2433);
      const islandBase = Color(0x33111112);
      const islandEffect = Color(0xCC233F60);
      const messageBar = Color(0xFF542871);
      final previousLook = Look.current;
      Look.current = Look.defaults
          .withColour(Surface.ground, Brightness.dark, ground)
          .withColour(Surface.islands, Brightness.dark, Colors.green)
          .withColour(Surface.chatIslands, Brightness.dark, islandBase)
          .withColour(Surface.messageBar, Brightness.dark, messageBar)
          .withEffects(Surface.messageBar, [Effect(EffectKind.blur)])
          .withEffects(Surface.chatIslands, [
            Effect(EffectKind.blur, const {'radius': 12.0}),
            Effect(EffectKind.color, {'colour': islandEffect.toARGB32()}),
            Effect(EffectKind.noise, const {'noise': 0.12}),
          ]);
      addTearDown(() => Look.current = previousLook);
      final now = DateTime.now();
      final agents = Agents.instance
        ..signedInForTest = true
        ..talksForTest = ((chat) => TalkFeed.held(chat, [
          ChatItem(
            id: 'hello',
            seq: 1,
            kind: 'text',
            body: const {'text': 'Hello'},
            at: now,
          ),
        ]))
        ..workers = [
          AgentWorker(
            id: 'worker',
            name: 'Desk',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'claude', label: 'Claude')],
          ),
        ]
        ..chats = [
          Chat(
            id: 'floating',
            title: 'Floating',
            agent: 'claude',
            workerId: 'worker',
            inChat: true,
            state: ChatState.idle,
            updatedAt: now,
          ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..talksForTest = null
          ..chats = const [];
      });
      await pump(tester, 'en', const ChatScreen(chat: 'floating'));
      // The talk runs up under the islands, kept clear at rest by its padding.
      final head = tester.getRect(
        find.ancestor(of: find.text('Floating'), matching: find.byType(Island)),
      );
      final talk = tester.getRect(find.byType(TalkView));
      expect(talk.top, lessThan(head.top));
      expect(
        tester.widget<TalkView>(find.byType(TalkView)).padding.top,
        greaterThanOrEqualTo(head.bottom - talk.top),
      );
      // Each uses the in-chat surface for its own fill and effects.
      for (final island in tester.widgetList<Island>(find.byType(Island))) {
        expect(island.surface, Surface.chatIslands);
        expect(island.onGround, isTrue);
      }
      final firstFilters = [
        for (final island in find.byType(Island).evaluate())
          tester.widget<BackdropFilter>(
            find
                .descendant(
                  of: find.byWidget(island.widget),
                  matching: find.byType(BackdropFilter),
                )
                .first,
          ),
      ];
      expect(firstFilters.length, greaterThanOrEqualTo(3));
      expect(firstFilters.first.backdropGroupKey, isNotNull);
      expect(firstFilters.map((f) => f.backdropGroupKey).toSet(), hasLength(1));
      final headSurface = find.descendant(
        of: find.ancestor(
          of: find.text('Floating'),
          matching: find.byType(Island),
        ),
        matching: find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.chatIslands,
        ),
      );
      expect(
        SurfaceBox.drawnOf(
          tester.element(headSurface),
          Surface.chatIslands,
        ).colour,
        islandBase,
      );
      final viewport = find.descendant(
        of: find.byType(TalkView),
        matching: find.byType(CustomScrollView),
      );
      final screen = tester.getRect(find.byType(ChatScreen));
      expect(tester.getRect(viewport).top, screen.top);
      expect(head.top, greaterThanOrEqualTo(screen.top + 30));
      final bottom = screen.bottom;
      expect(tester.getRect(viewport).bottom, closeTo(bottom, 1));
      final field = find.byType(TextField);
      final fieldBounds = tester.getRect(field);
      expect(fieldBounds.bottom, lessThan(bottom - 24));
      // The selected tint is fully opaque, so no blur can show through.
      expect(messageBarSurface, findsOneWidget);
      expect(messageBarFilters, findsNothing);

      final topFade = find.byWidgetPredicate((w) => w is EdgeFade && w.atTop);
      final bottomFade = find.byWidgetPredicate(
        (w) => w is EdgeFade && !w.atTop,
      );
      final topBounds = tester.getRect(topFade);
      final bottomBounds = tester.getRect(bottomFade);
      expect(topBounds.top, screen.top);
      expect(topBounds.bottom, greaterThan(head.bottom));
      expect(bottomBounds.top, lessThan(fieldBounds.top));
      expect(bottomBounds.bottom, bottom);
      final islands = Color.alphaBlend(
        islandBase,
        Color.alphaBlend(islandEffect, ground),
      );
      for (final (fade, inner, edge, colour) in [
        (topFade, Alignment.bottomCenter, Alignment.topCenter, islands),
        (bottomFade, Alignment.topCenter, Alignment.bottomCenter, messageBar),
      ]) {
        final paint = find.descendant(
          of: fade,
          matching: find.byType(DecoratedBox),
        );
        expect(paint.hitTestable(), findsNothing);
        final box =
            tester.widget<DecoratedBox>(paint).decoration as BoxDecoration;
        final gradient = box.gradient! as LinearGradient;
        expect(gradient.begin, inner);
        expect(gradient.end, edge);
        expect(gradient.colors, [
          colour.withValues(alpha: 0),
          colour.withValues(alpha: 0.8),
        ]);
      }

      // The bottom fade stays behind the field as the keyboard lifts it.
      tester.view.viewInsets = const FakeViewPadding(bottom: 600);
      tester.view.padding = const FakeViewPadding(top: 90);
      await tester.pump();
      final lift = fieldBounds.bottom - tester.getRect(field).bottom;
      expect(lift, closeTo(176, 1));
      expect(tester.getRect(bottomFade), bottomBounds.translate(0, -lift));
      expect(tester.getRect(topFade), topBounds);

      // Dismissed during an interruption, before Flutter drops its inset.
      addTearDown(KeyboardGap.instance.forget);
      KeyboardGap.instance.take({
        'visible': false,
        'sliding': false,
        'reach': 0,
        'ime': 0,
        'nav': 24,
        'below': 0,
      });
      await tester.pump();
      expect(tester.getRect(field), fieldBounds);
      expect(tester.getRect(bottomFade), bottomBounds);
      tester.view.resetViewInsets();
      tester.view.padding = insets;
      await tester.pump();

      agents.workers = [
        AgentWorker(
          id: 'worker',
          name: 'Desk',
          seenAt: now.subtract(const Duration(minutes: 5)),
          dirs: const [],
          agents: const [AgentKind(id: 'claude', label: 'Claude')],
        ),
      ];
      await agents.load();
      await tester.pump();

      final notice = find.textContaining('Desk has been offline since');
      expect(notice, findsOneWidget);
      expect(bottomFade, findsNothing);
      expect(tester.widget<TalkOverlap>(find.byType(TalkOverlap)).height, 0);
      expect(
        tester.getRect(viewport).bottom,
        lessThan(tester.getRect(notice).top),
      );
    });

    Future<TalkFeed> sendWhileAway(
      WidgetTester tester, {
      int status = 201,
      Future<int>? answer,
      bool workerOnline = false,
      ChatState initialState = ChatState.running,
      Map<String, Object?> Function()? readChat,
    }) async {
      final now = DateTime.now();
      final feed = TalkFeed.held('away-talk', const []);
      final agents = Agents.instance
        ..signedInForTest = true
        ..talksForTest = ((_) => feed)
        ..workers = [
          AgentWorker(
            id: 'worker',
            name: 'Desk',
            seenAt: workerOnline
                ? now
                : now.subtract(const Duration(minutes: 5)),
            dirs: const [],
            agents: const [AgentKind(id: 'claude', label: 'Claude')],
          ),
        ]
        ..chats = [
          Chat(
            id: 'away-talk',
            title: 'Left working',
            agent: 'claude',
            workerId: 'worker',
            session: 'opened-session',
            inChat: true,
            // Its worker went mid-turn: the row still says so.
            state: initialState,
            updatedAt: now,
          ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..talksForTest = null
          ..chats = const [];
        agents.draftOf('away-talk').value = '';
      });

      final s = S.forCode('en');
      await pump(tester, 'en', const ChatScreen(chat: 'away-talk'));
      // Set once the screen is up, so the list's own reads stay off.
      final sent = <Map<String, dynamic>>[];
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            if (request.method == 'GET' && readChat != null) {
              return http.Response(
                jsonEncode([
                  if (request.url.path == '/rest/v1/chats') readChat(),
                ]),
                200,
                request: request,
              );
            }
            if (request.url.path == '/rest/v1/chat_in') {
              final row = jsonDecode(request.body) as Map<String, dynamic>;
              if (row['kind'] == 'line') sent.add(row);
            }
            final code = request.method == 'POST' && answer != null
                ? await answer
                : status;
            return http.Response('', code, request: request);
          }),
        ),
      ))!;
      agents.clientForTest = client;
      addTearDown(() async {
        agents.clientForTest = null;
        await client.dispose();
      });

      // Nobody is there to stop: the button is Send, not Stop.
      expect(find.byTooltip(s.chatInterrupt), findsNothing);
      expect(find.byTooltip(s.chatSendNow), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Still there?');
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(find.byTooltip(s.chatSendNow));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      if (answer == null) expect(sent.map((r) => r['data']), ['Still there?']);
      return feed;
    }

    for (final accepted in [true, false]) {
      testWidgets(
        'Send replaces Finished immediately and handles ${accepted ? 'a missed final broadcast' : 'a failed insert'}',
        (tester) async {
          final response = Completer<int>();
          final row = <String, Object?>{
            'id': 'away-talk',
            'agent': 'claude',
            'title': 'Left working',
            'worker_id': 'worker',
            'mode': 'chat',
            'session': 'opened-session',
            'state': 'finished',
          };
          final feed = await sendWhileAway(
            tester,
            answer: response.future,
            workerOnline: true,
            initialState: ChatState.finished,
            readChat: () => row,
          );
          final s = S.forCode('en');
          Finder status(String label) =>
              find.textContaining(label, findRichText: true);
          expect(status(s.chatFinished), findsNothing);
          expect(status('${s.chatRunning} · '), findsOneWidget);
          expect(find.byTooltip(s.chatInterrupt), findsOneWidget);
          expect(find.byIcon(Icons.schedule_rounded), findsNothing);
          expect(
            tester.widget<TextField>(find.byType(TextField)).controller!.text,
            isEmpty,
          );

          await tester.runAsync(() async {
            response.complete(accepted ? 201 : 400);
            await Future<void>.delayed(const Duration(milliseconds: 20));
          });
          await tester.pump();
          expect(status(s.chatSending), findsNothing);
          if (accepted) {
            expect(status(s.chatFinished), findsNothing);
            expect(status('Message queued'), findsNothing);
            expect(status('${s.chatRunning} · '), findsOneWidget);
            expect(find.byTooltip(s.chatInterrupt), findsOneWidget);
            // The live worker state arrives before the persistent chat row.
            feed.state.value = 'running';
            await tester.pump();
            expect(status('${s.chatRunning} · '), findsOneWidget);
            expect(status('Message queued'), findsNothing);
            expect(find.byTooltip(s.chatInterrupt), findsOneWidget);

            final agents = Agents.instance;
            final before = agents.chat('away-talk')!.updatedAt;
            Future<void> refreshAt(DateTime at) async {
              row['updated_at'] = at.toUtc().toIso8601String();
              await tester.runAsync(agents.load);
              await tester.pump();
            }

            // A read of the same row must leave the live state in place.
            await refreshAt(before);
            expect(status('${s.chatRunning} · '), findsOneWidget);
            expect(find.byTooltip(s.chatInterrupt), findsOneWidget);

            // Renaming also touches updated_at while the old state is saved.
            row['title'] = 'Renamed while working';
            await refreshAt(before.add(const Duration(seconds: 1)));
            expect(status('${s.chatRunning} · '), findsOneWidget);
            expect(find.byTooltip(s.chatInterrupt), findsOneWidget);

            // Both the persisted Running row and Finished broadcast were
            // missed. The newer row reports the same state as at the tap.
            await refreshAt(before.add(const Duration(seconds: 2)));
            expect(status('${s.chatRunning} · '), findsNothing);
            expect(status(s.chatFinished), findsOneWidget);
            expect(find.byTooltip(s.chatInterrupt), findsNothing);
            expect(find.byTooltip(s.chatSendNow), findsOneWidget);
          } else {
            expect(status(s.chatFinished), findsOneWidget);
            expect(status(s.chatSendFailed), findsOneWidget);
            expect(find.text('Still there?'), findsOneWidget);
          }
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    testWidgets('sends to a chat whose worker is away', (tester) async {
      await sendWhileAway(tester);
      expect(
        find.textContaining('Desk has been offline since'),
        findsOneWidget,
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
    });

    testWidgets('puts a message that could not be sent back in the field', (
      tester,
    ) async {
      await sendWhileAway(tester, status: 500);
      expect(find.text(S.forCode('en').chatSendFailed), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Still there?',
      );
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('keeps a failed message ahead of what was typed since', (
      tester,
    ) async {
      final failure = Completer<int>();
      await sendWhileAway(tester, answer: failure.future);
      await tester.enterText(find.byType(TextField), 'Next one');
      await tester.runAsync(() async {
        failure.complete(500);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Still there?\nNext one',
      );
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('keeps a failed message for a chat left before it failed', (
      tester,
    ) async {
      final failure = Completer<int>();
      await sendWhileAway(tester, answer: failure.future);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        failure.complete(500);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      expect(Agents.instance.draftOf('away-talk').value, 'Still there?');
    });

    test('words shown before the worker has them are pending, and can be '
        'taken back until it writes them', () {
      final feed = TalkFeed.held('c', const []);
      addTearDown(feed.dispose);
      feed.said('Hello', 'k1');
      expect(feed.items.single.id, 'uk1');
      expect(TalkFeed.pending(feed.items.single), isTrue);
      feed.unsaid('k1');
      expect(feed.items, isEmpty);

      feed
        ..said('Again', 'k2')
        ..hearItem({
          'id': 'uk2',
          'seq': 4,
          'kind': 'user',
          'body': {'text': 'Again'},
        })
        ..unsaid('k2');
      expect(feed.items.single.id, 'uk2');
      expect(TalkFeed.pending(feed.items.single), isFalse);
    });

    group('a line over a chat\'s channel', () {
      late List<http.Request> requests;
      late int insertStatus;
      late Completer<void>? firstInsert;
      late List<Map<String, dynamic>> queued;
      late SupabaseClient client;

      setUp(() {
        requests = [];
        insertStatus = 201;
        firstInsert = null;
        queued = [];
        client = SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          // No socket: broadcasts fall back to REST, where they are seen.
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
          ),
          httpClient: MockClient((request) async {
            requests.add(request);
            final path = request.url.path;
            if (path == '/rest/v1/chat_in' && request.method == 'POST') {
              if ((jsonDecode(request.body) as Map)['data'] == 'First') {
                await firstInsert?.future;
              }
              return http.Response('', insertStatus, request: request);
            }
            if (path == '/rest/v1/chat_in') {
              return http.Response(jsonEncode(queued), 200, request: request);
            }
            if (path.startsWith('/rest/v1/')) {
              return http.Response('[]', 200, request: request);
            }
            return http.Response('', 202, request: request);
          }),
        );
        Agents.instance.clientForTest = client;
      });

      tearDown(() async {
        Agents.instance.clientForTest = null;
        await client.dispose();
      });

      bool broadcast(http.Request r) => r.url.path.endsWith('/api/broadcast');
      bool inserted(http.Request r) =>
          r.url.path == '/rest/v1/chat_in' && r.method == 'POST';

      test('is broadcast only after its row is kept', () async {
        final feed = Agents.instance.talk('c-ok');
        await Agents.instance.line('c-ok', 'Hi', over: feed);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final insert = requests.indexWhere(inserted);
        final cast = requests.indexWhere(broadcast);
        expect(insert, isNonNegative);
        expect(cast, greaterThan(insert));
        expect(TalkFeed.pending(feed.items.single), isTrue);
        feed.dispose();
      });

      test(
        'a second input waits for the first insert in the same chat',
        () async {
          final gate = firstInsert = Completer<void>();
          final first = Agents.instance.line('ordered', 'First');
          final second = Agents.instance.line('ordered', 'Second');
          await Future<void>.delayed(Duration.zero);
          expect(requests.where(inserted), hasLength(1));
          gate.complete();
          await Future.wait([first, second]);
          final rows = requests
              .where(inserted)
              .map((r) => jsonDecode(r.body) as Map)
              .toList();
          expect(rows.map((r) => r['data']), ['First', 'Second']);
          expect(rows.map((r) => r['key']).toSet(), hasLength(2));
        },
      );

      test('is never broadcast, and taken back, when its row fails', () async {
        insertStatus = 500;
        final feed = Agents.instance.talk('c-fail');
        await expectLater(
          Agents.instance.line('c-fail', 'Hi', over: feed),
          throwsA(anything),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(requests.where(broadcast), isEmpty);
        expect(feed.items, isEmpty);
        feed.dispose();
      });

      /// A line sent, its chat left and opened again (the queue read then,
      /// without it), and only then its row kept, or refused.
      Future<TalkFeed> reopenedWhileSending(String chat, int status) async {
        const session = {
          'access_token': 'token',
          'token_type': 'bearer',
          'user': {'id': 'me'},
        };
        final answer = Completer<int>();
        final held = client;
        client = SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
          ),
          httpClient: MockClient((request) async {
            final path = request.url.path;
            if (path == '/rest/v1/chat_in' && request.method == 'POST') {
              return http.Response('', await answer.future, request: request);
            }
            if (path.startsWith('/rest/v1/')) {
              return http.Response('[]', 200, request: request);
            }
            return http.Response('', 202, request: request);
          }),
        );
        await held.dispose();
        await client.auth.recoverSession(jsonEncode(session));
        Agents.instance.clientForTest = client;

        final feed = Agents.instance.talk(chat);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(feed.loaded, isTrue);
        final sending = Agents.instance.line(chat, 'Hi', over: feed);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(feed.items, hasLength(1));
        feed.dispose();
        final again = Agents.instance.talk(chat);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        answer.complete(status);
        if (status < 300) {
          await sending;
        } else {
          await expectLater(sending, throwsA(anything));
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return again;
      }

      test(
        'one refused after its chat is left is not shown on reopening',
        () async {
          final again = await reopenedWhileSending('c-refused', 500);
          expect(again.items, isEmpty);
          again.dispose();
          // Nor once that feed is left and the chat opened once more.
          final more = Agents.instance.talk('c-refused');
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(more.items, isEmpty);
          more.dispose();
        },
      );

      test(
        'one kept after its chat is left shows in the chat reopened',
        () async {
          final again = await reopenedWhileSending('c-kept', 201);
          expect(again.items.single.text, 'Hi');
          expect(TalkFeed.pending(again.items.single), isTrue);
          again.dispose();
        },
      );
      test('one kept after its chat is left shows when opened later, its row '
          'taken by its worker meanwhile', () async {
        const chat = 'c-taken';
        final answer = Completer<int>();
        final held = client;
        client = SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
          ),
          httpClient: MockClient((request) async {
            final path = request.url.path;
            if (path == '/rest/v1/chat_in' && request.method == 'POST') {
              return http.Response('', await answer.future, request: request);
            }
            // The queue read on opening: its row is gone already.
            if (path.startsWith('/rest/v1/')) {
              return http.Response('[]', 200, request: request);
            }
            return http.Response('', 202, request: request);
          }),
        );
        await held.dispose();
        await client.auth.recoverSession(
          jsonEncode({
            'access_token': 'token',
            'token_type': 'bearer',
            'user': {'id': 'me'},
          }),
        );
        Agents.instance.clientForTest = client;

        final feed = Agents.instance.talk(chat);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final sending = Agents.instance.line(chat, 'Hi', over: feed);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final key = feed.items.single.id.substring(1);
        // Left before its row was kept: nothing of it to keep.
        feed.dispose();
        answer.complete(201);
        await sending;

        final again = Agents.instance.talk(chat);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(again.items.single.id, 'u$key');
        expect(TalkFeed.pending(again.items.single), isTrue);
        // Written back: once only, and not on its way any more.
        again.hearItem({
          'id': 'u$key',
          'seq': 3,
          'kind': 'user',
          'body': {'text': 'Hi'},
        });
        again.dispose();
        final more = Agents.instance.talk(chat);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(more.items.single.id, 'u$key');
        expect(TalkFeed.pending(more.items.single), isFalse);
        more.dispose();
      });

      test(
        'a held chat drops withdrawals from another device on reopen and refresh',
        () async {
          const id = 'removed-elsewhere';
          final agents = Agents.instance;
          final row = {
            'id': id,
            'mode': 'chat',
            'agent': 'codex',
            'state': 'waiting',
            'updated_at': DateTime.now().toIso8601String(),
          };
          void heard(PostgresChangeEvent event) => agents.heard(
            'chats',
            PostgresChangePayload(
              schema: 'public',
              table: 'chats',
              eventType: event,
              commitTimestamp: DateTime.now(),
              newRecord: row,
              oldRecord: const {},
              errors: null,
            ),
          );
          heard(PostgresChangeEvent.insert);
          final feed = agents.talk(id);
          await agents.line(id, 'Remove on reopen', over: feed);
          feed.dispose();
          queued = [
            {'key': 'two', 'data': 'Remove on refresh'},
          ];
          final reopened = agents.talk(id);
          await pumpEventQueue();
          expect(reopened.items.single.text, 'Remove on refresh');
          queued = [];
          reopened.said('Still uploading', 'three');
          heard(PostgresChangeEvent.update);
          await pumpEventQueue();
          expect(reopened.items.single.text, 'Still uploading');
          reopened.dispose();
          final again = agents.talk(id);
          expect(again.items, isEmpty);
          again.dispose();
        },
      );

      test('still waiting is shown again when the chat is reopened', () async {
        final feed = Agents.instance.talk('c-away');
        await Agents.instance.line('c-away', 'Hi', over: feed);
        final key = feed.items.single.id.substring(1);
        feed.dispose();
        // The row the worker has not taken yet.
        queued = [
          {
            'id': 1,
            'chat_id': 'c-away',
            'kind': 'line',
            'data': 'Hi',
            'key': key,
            'created_at': '2026-12-07T10:00:00Z',
          },
        ];
        final again = Agents.instance.talk('c-away');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(again.items.single.text, 'Hi');
        expect(again.items.single.id, 'u$key');
        expect(TalkFeed.pending(again.items.single), isTrue);
        again.dispose();
      });
    });

    Future<void> checkDraftPhoto(
      WidgetTester tester, {
      required bool expanded,
    }) async {
      const photo = Attachment(
        file: 'picked/photo.png',
        name: 'photo.png',
        mime: 'image/png',
      );
      final dir = Directory.systemTemp.createTempSync('caldo_chat_photo');
      final attachments = Attachments.instance;
      final previousDir = attachments.dir;
      attachments.dir = dir.path;
      addTearDown(() {
        attachments.dir = previousDir;
        dir.deleteSync(recursive: true);
      });
      attachments.fileOf(photo)!
        ..createSync(recursive: true)
        ..writeAsBytesSync(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAACgAAAAUCAIAAABwJOjsAAAAJElEQVR4nGMICW8YEMQwavGo'
            'xaMWj1o8avGoxaMWj1o8ciwGAOR0po4n7NN/AAAAAElFTkSuQmCC',
          ),
        );
      const picker = MethodChannel('caldo/attachments');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(picker, (call) async {
        if (call.method == 'galleryPage') {
          return {'access': 'none', 'photos': [], 'more': false};
        }
        expect(call.method, 'pick');
        expect(call.arguments, {'from': 'files'});
        return {
          'attached': [photo.toJson()],
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(picker, null));

      const id = 'draft-photo-chat';
      final now = DateTime.now();
      final agents = Agents.instance
        ..signedInForTest = true
        ..workers = [
          AgentWorker(
            id: 'worker',
            name: 'Desk',
            seenAt: now,
            dirs: const [],
            agents: const [AgentKind(id: 'shell', label: 'Shell', files: true)],
          ),
        ]
        ..chats = [
          Chat(
            id: id,
            workerId: 'worker',
            agent: 'shell',
            title: 'Draft photo',
            state: ChatState.running,
            updatedAt: now,
          ),
        ];
      addTearDown(() {
        agents
          ..signedInForTest = null
          ..chats = const [];
        agents.draftOf(id).value = '';
      });

      final s = S.forCode('en');
      await pump(tester, 'en', const ChatScreen(chat: id));
      // A terminal resize can follow the chip appearing. It is the only
      // network call allowed while previewing an attachment.
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          httpClient: MockClient((request) async {
            expect(request.url.path, '/rest/v1/chat_in');
            expect(jsonDecode(request.body)['kind'], 'size');
            return http.Response('', 201, request: request);
          }),
        ),
      ))!;
      agents.clientForTest = client;
      addTearDown(() async {
        agents.clientForTest = null;
        await client.dispose();
      });
      await showCommandField(tester);
      await tester.tap(find.byTooltip(s.chatAttachFiles));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.attachFile));
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      const draft = 'My draft\nSecond line\nThird line';
      await tester.enterText(field, draft);
      await tester.pump();
      await tester.tap(find.byTooltip(s.chatAsTerminal));
      await tester.pump();
      expect(field, findsNothing);
      await showCommandField(tester);
      expect(find.text(draft), findsOneWidget);
      if (expanded) {
        await tester.tap(find.byTooltip(s.chatExpandComposer));
        await tester.pumpAndSettle();
      }
      expect(tester.widget<TextField>(field).expands, expanded);
      expect(find.byTooltip(s.chatSendNow), findsOneWidget);

      expect(find.text(photo.name), findsAtLeastNWidgets(1));
      expect(find.byType(Image), findsNothing);
      expect(find.byType(InteractiveViewer), findsNothing);

      await tester.tap(find.byTooltip(s.delete).last);
      await tester.pumpAndSettle();
      expect(find.text(photo.name), findsNothing);
      expect(find.text(draft), findsOneWidget);
      expect(find.byTooltip(s.chatSendNow), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }

    for (final expanded in [false, true]) {
      testWidgets(
        'shows a draft photo as a removable filename in the ${expanded ? 'expanded' : 'compact'} composer',
        (tester) => checkDraftPhoto(tester, expanded: expanded),
      );
    }

    testWidgets('shows a task chat as its task until it starts', (
      tester,
    ) async {
      final agents = Agents.instance;
      const id = 'task-chat';
      Chat chat(ChatState state) => Chat(
        id: id,
        agent: 'claude',
        inChat: true,
        title: 'Queued task',
        taskUuid: 'task',
        state: state,
        preface: 'Original instructions',
        prompt: 'Original instructions\n\nTask from Caldo: Queued task',
        updatedAt: DateTime.now(),
      );
      agents.chats = [chat(ChatState.waiting)];
      addTearDown(() => agents.chats = const []);
      await pump(tester, 'en', const ChatScreen(chat: id));
      final s = S.forCode('en');
      // No Edit button: the card itself is tapped to edit.
      expect(find.text(s.chatEditTask), findsNothing);
      final edit = find.byKey(const ValueKey('heldTask'));
      expect(edit, findsOneWidget);
      expect(find.text('Original instructions'), findsOneWidget);
      expect(find.text(s.chatStartNow), findsOneWidget);

      await tester.tap(edit);
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      expect(
        tester.widget<TextField>(fields.first).controller!.text,
        'Queued task',
      );
      expect(
        tester.widget<TextField>(fields.last).controller!.text,
        'Original instructions',
      );
      await tester.tap(find.text(s.cancel));
      await tester.pumpAndSettle();

      // Queued for its worker: still editable, no longer to be started.
      agents.chats = [chat(ChatState.asked)];
      await agents.load();
      await tester.pump();
      expect(edit, findsOneWidget);
      expect(find.text(s.chatStartNow), findsNothing);

      agents.chats = [chat(ChatState.running)];
      await agents.load();
      await tester.pump();
      expect(edit, findsNothing);
    });

    testWidgets('a held chat queues messages until explicitly started', (
      tester,
    ) async {
      final agents = Agents.instance;
      const id = 'held-chat';
      final row = {
        'id': id,
        'title': 'Held chat',
        'agent': 'codex',
        'mode': 'chat',
        'state': 'waiting',
        'prompt': 'Held chat',
        'updated_at': DateTime.now().toIso8601String(),
      };
      // What reached the server, in order: input left for the worker and
      // changes to the chat's row.
      final sent = <String>[];
      String? firstKey;
      final edits = <Map>[];
      final secondSaved = Completer<void>();
      final startSaved = Completer<void>();
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            final table = request.url.pathSegments.last;
            if (request.method == 'POST' && table == 'chat_in') {
              final fields = jsonDecode(request.body) as Map<String, dynamic>;
              expect(fields['chat_id'], id);
              firstKey ??= fields['key'] as String;
              sent.add('${fields['kind']} ${fields['data']}');
              if (fields['data'] == 'Two more') await secondSaved.future;
              return http.Response('', 201, request: request);
            }
            if (table == 'chat_in' && firstKey != null) {
              // The line is still queued. A stale read must not undo the
              // acknowledged edit when the chat reopens.
              return http.Response(
                jsonEncode([
                  {'key': firstKey, 'data': 'One more'},
                ]),
                200,
                request: request,
              );
            }
            if (table == 'edit_queued_message') {
              edits.add(jsonDecode(request.body) as Map);
              return http.Response(
                edits.length == 1
                    ? 'null'
                    : '{"edit_version":1,"excerpt":null}',
                200,
                headers: {'content-type': 'application/json'},
                request: request,
              );
            }
            if (request.method == 'PATCH') {
              expect(table, 'chats');
              expect(request.url.queryParameters['id'], 'eq.$id');
              final fields = jsonDecode(request.body) as Map<String, dynamic>;
              if (fields.containsKey('state')) {
                expect(request.url.queryParameters['state'], 'eq.waiting');
                sent.add('state ${fields['state']}');
                await startSaved.future;
              } else {
                expect(
                  request.url.queryParameters['state'],
                  'in.("waiting","new")',
                );
                expect(fields.keys, ['prompt']);
                if (row['state'] == 'running') {
                  return http.Response('[]', 200, request: request);
                }
              }
              row.addAll(fields.cast<String, String>());
            }
            return http.Response(
              jsonEncode(table == 'chats' ? [row] : []),
              200,
              request: request,
            );
          }),
        ),
      ))!;
      agents
        ..clientForTest = client
        ..chats = [Chat.fromJson(row)];
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..chats = const [];
        await client.dispose();
      });

      Future<void> settle() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
      }

      await pump(tester, 'en', const ChatScreen(chat: id));
      await settle();
      final s = S.forCode('en');
      Finder said(String text) =>
          find.descendant(of: find.byType(TalkView), matching: find.text(text));
      // Told its title, that is the message it stands as having been sent.
      expect(find.byKey(const ValueKey('heldTask')), findsNothing);
      expect(said('Held chat'), findsOneWidget);
      expect(find.byKey(const ValueKey('heldStart')), findsOneWidget);

      Future<void> edit(String text) async {
        await tester.tap(said(text));
        await tester.pumpAndSettle();
        expect(find.text(s.chatCopy), findsOneWidget);
        expect(find.text(s.select), findsNothing);
        await tester.tap(find.text(s.chatEdit));
        await tester.pumpAndSettle();
      }

      // The opening still has its task editor, now reached through Edit.
      final todo = find.byType(TextField).last;
      final save = find.text(s.save);
      await edit('Held chat');
      expect(find.text(s.chatEditTask), findsOneWidget);
      expect(tester.widget<TextField>(todo).controller!.text, '');
      await tester.enterText(todo, '  Original message  ');
      await tester.tap(save);
      await settle();
      expect(row['state'], 'waiting');
      expect(row['prompt'], 'Original message');
      expect(said('Original message'), findsOneWidget);
      expect(said('Held chat'), findsNothing);

      // Emptied again, it is told its title once more.
      await edit('Original message');
      await tester.enterText(todo, '');
      await tester.tap(save);
      await settle();
      expect(row['prompt'], 'Held chat');
      expect(said('Held chat'), findsOneWidget);

      await edit('Held chat');
      await tester.enterText(todo, 'Too late');
      row['state'] = 'running';
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(row['prompt'], 'Held chat');
      expect(find.text(s.chatFirstMessageClosed), findsOneWidget);
      expect(tester.widget<TextField>(todo).controller!.text, 'Too late');
      Navigator.of(tester.element(todo)).pop();
      ScaffoldMessenger.of(tester.element(todo)).removeCurrentSnackBar();
      await tester.pumpAndSettle();
      row['state'] = 'waiting';

      // Sending clears the composer and leaves the chat waiting.
      final field = find.byType(TextField);
      final start = find.byKey(const ValueKey('heldStart'));
      final stopStart = find.byTooltip(s.chatStop);
      await tester.enterText(field, 'One more');
      await tester.pump();
      await tester.tap(find.byTooltip(s.chatSendNow));
      await settle();
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(said('One more'), findsOneWidget);
      expect(
        tester.getTopLeft(said('Held chat')).dy,
        lessThan(tester.getTopLeft(said('One more')).dy),
      );
      expect(sent, ['line One more']);
      expect(stopStart, findsNothing);
      expect(start, findsOneWidget);

      await tester.enterText(field, 'My draft');
      await edit('One more');
      expect(tester.widget<TextField>(field).controller!.text, 'One more');
      await tester.enterText(field, '');
      await tester.pump();
      expect(start, findsNothing);
      await tester.enterText(field, 'Revised');
      await tester.pump();
      await tester.tap(find.byTooltip(s.save));
      await settle();
      expect(find.text(s.chatEditFailed), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, 'Revised');
      expect(said('One more'), findsOneWidget);
      ScaffoldMessenger.of(tester.element(field)).removeCurrentSnackBar();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(s.save));
      await settle();
      expect(edits, hasLength(2));
      expect(edits.last, {
        'p_chat': id,
        'p_key': firstKey,
        'p_before': 'One more',
        'p_version': 0,
        'p_text': 'Revised',
      });
      expect(tester.widget<TextField>(field).controller!.text, 'My draft');
      expect(said('Revised'), findsOneWidget);
      expect(said('One more'), findsNothing);
      expect(sent, ['line One more']);
      expect(agents.chat(id)?.state, ChatState.waiting);

      await edit('Revised');
      await tester.enterText(field, 'Discard this change');
      final cancel = MaterialLocalizations.of(
        tester.element(field),
      ).cancelButtonLabel;
      await tester.tap(find.byTooltip(cancel));
      await settle();
      expect(tester.widget<TextField>(field).controller!.text, 'My draft');
      expect(edits, hasLength(2));

      await tester.pumpWidget(const SizedBox.shrink());
      await pump(tester, 'en', const ChatScreen(chat: id));
      expect(said('Revised'), findsOneWidget);
      await tester.enterText(field, 'Two more');
      await tester.pump();
      await tester.tap(find.byTooltip(s.chatSendNow));
      await tester.pump();
      expect(said('Two more'), findsOneWidget);
      expect(sent, ['line One more', 'line Two more']);
      expect(agents.chat(id)?.state, ChatState.waiting);

      // One label covers Start, the pending write and the claimed turn.
      final status = find.textContaining('${s.chatRunning} · ');
      expect(find.textContaining('${s.agentWaiting} · '), findsOneWidget);
      await tester.tap(start);
      await tester.pump();
      expect(status, findsOneWidget);
      expect(stopStart, findsOneWidget);
      expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
      expect(sent, ['line One more', 'line Two more']);
      expect(agents.chat(id)?.state, ChatState.waiting);
      secondSaved.complete();
      await tester.pump();
      expect(sent, ['line One more', 'line Two more', 'state new']);
      startSaved.complete();
      await settle();
      expect(agents.chat(id)?.state, ChatState.asked);
      expect(find.byKey(const ValueKey('heldStart')), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(status, findsOneWidget);
      expect(
        tester.widget<TextField>(field).decoration!.hintText,
        s.chatMessage,
      );
      expect(stopStart, findsOneWidget);

      // The opening can still be stopped while the worker has yet to claim it.
      await tester.pump(const Duration(seconds: 11));
      await tester.pumpAndSettle();
      expect(status, findsOneWidget);
      expect(stopStart, findsOneWidget);
      expect(find.byKey(const ValueKey('heldStart')), findsNothing);
      expect(sent, hasLength(3));

      await tester.pumpWidget(const SizedBox.shrink());
      await pump(tester, 'en', const ChatScreen(chat: id));
      expect(stopStart, findsOneWidget);
      await tester.enterText(field, 'While queued');
      await tester.pump();
      expect(status, findsOneWidget);
      await tester.tap(find.byTooltip(s.chatSendNow));
      await settle();
      expect(sent, hasLength(4));
      expect(sent.last, 'line While queued');
      expect(stopStart, findsOneWidget);

      row['state'] = 'running';
      row['session'] = 'opened-session';
      await tester.runAsync(agents.load);
      await tester.pump();
      expect(agents.chat(id)?.state, ChatState.running);
      expect(stopStart, findsNothing);
      expect(status, findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final claimed in [false, true]) {
      testWidgets(
        'Stop during Start reaches the worker before the start response (claimed: $claimed)',
        (tester) async {
          final id = 'stop-starting-$claimed';
          final s = S.forCode('en');
          final agents = Agents.instance;
          final row = {
            'id': id,
            'agent': 'codex',
            'mode': 'chat',
            'state': 'waiting',
            'prompt': 'Held chat',
            'updated_at': DateTime.now().toIso8601String(),
          };
          final startSaved = Completer<void>();
          final writes = <String>[];
          final client = (await tester.runAsync(
            () async => SupabaseClient(
              'https://example.invalid',
              'anon',
              authOptions: const AuthClientOptions(autoRefreshToken: false),
              realtimeClientOptions: RealtimeClientOptions(
                transport: (_, _) => throw StateError('Realtime unavailable'),
                disconnectOnEmptyChannelsAfter: Duration.zero,
              ),
              httpClient: MockClient((request) async {
                final table = request.url.pathSegments.last;
                if (request.method == 'PATCH' && table == 'chats') {
                  final state = jsonDecode(request.body)['state'] as String;
                  writes.add(state);
                  expect(request.url.queryParameters['id'], 'eq.$id');
                  if (state == 'new') {
                    expect(request.url.queryParameters['state'], 'eq.waiting');
                    await startSaved.future;
                    row['state'] = 'new';
                    return http.Response(
                      jsonEncode([row]),
                      200,
                      request: request,
                    );
                  }
                  expect(state, 'ended');
                  expect(request.url.queryParameters['state'], 'eq.new');
                  if (claimed) {
                    row['state'] = 'running';
                    return http.Response('[]', 200, request: request);
                  }
                  row['state'] = 'ended';
                  return http.Response(
                    jsonEncode([row]),
                    200,
                    request: request,
                  );
                }
                if (request.method == 'POST' && table == 'chat_in') {
                  final body = jsonDecode(request.body) as Map;
                  expect(body['chat_id'], id);
                  expect(body['data'], 'startup');
                  writes.add(body['kind'] as String);
                  return http.Response('', 201, request: request);
                }
                return http.Response(
                  jsonEncode(table == 'chats' ? [row] : []),
                  200,
                  request: request,
                );
              }),
            ),
          ))!;
          agents
            ..clientForTest = client
            ..chats = [Chat.fromJson(row)];
          addTearDown(() async {
            agents
              ..clientForTest = null
              ..chats = const [];
            await client.dispose();
          });

          await pump(tester, 'en', ChatScreen(chat: id));
          await tester.tap(find.byTooltip(s.chatStartNow));
          await tester.pump();
          await tester.pumpWidget(const SizedBox.shrink());
          await pump(tester, 'en', ChatScreen(chat: id));
          expect(find.byTooltip(s.chatStartNow), findsNothing);
          await tester.tap(find.byTooltip(s.chatStop));
          await tester.pump();
          expect(writes, ['new', 'stop']);
          expect(find.byTooltip(s.chatStop), findsOneWidget);
          expect(find.textContaining('${s.chatRunning} · '), findsOneWidget);
          expect(find.text(s.chatMessage), findsOneWidget);

          startSaved.complete();
          await tester.pumpAndSettle();
          expect(writes, ['new', 'stop', 'ended']);
          expect(find.byType(SnackBar), findsNothing);
          if (claimed) {
            expect(find.byTooltip(s.chatStop), findsOneWidget);
          } else {
            expect(agents.chat(id)?.state, ChatState.ended);
            expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
            expect(find.textContaining('${s.chatFinished} · '), findsOneWidget);
          }
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    for (final (caseName, errorCode, column) in [
      ('current schema', null, null),
      ('legacy schema cache', 'PGRST204', 'delivery_issue'),
      ('legacy database schema', '42703', 'delivery_issue'),
      ('another missing column', 'PGRST204', 'key'),
    ]) {
      testWidgets('Stop targets a delayed restart on $caseName', (
        tester,
      ) async {
        final id = 'cancel-delayed-restart-$caseName';
        final s = S.forCode('en');
        final feed = TalkFeed.held(id, const []);
        final agents = Agents.instance
          ..talksForTest = ((_) => feed)
          ..chats = [
            Chat(
              id: id,
              agent: 'codex',
              inChat: true,
              state: ChatState.ended,
              updatedAt: DateTime.now(),
            ),
          ];
        await pump(tester, 'en', ChatScreen(chat: id));
        final startSaved = Completer<void>();
        final commands = <Map<String, dynamic>>[];
        final retired = <String>[];
        final client = (await tester.runAsync(
          () async => SupabaseClient(
            'https://example.invalid',
            'anon',
            authOptions: const AuthClientOptions(autoRefreshToken: false),
            httpClient: MockClient((request) async {
              expect(request.url.path, '/rest/v1/chat_in');
              if (request.method == 'DELETE') {
                retired.add(request.url.queryParameters['key']!);
                return http.Response('', 204, request: request);
              }
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              commands.add(body);
              if (body['kind'] == 'start') await startSaved.future;
              if (body.containsKey('delivery_issue') && errorCode != null) {
                return http.Response(
                  jsonEncode({
                    'code': errorCode,
                    'message': "Column '$column' of 'chat_in' does not exist",
                  }),
                  400,
                  request: request,
                );
              }
              return http.Response('', 201, request: request);
            }),
          ),
        ))!;
        agents.clientForTest = client;
        addTearDown(() async {
          agents
            ..talksForTest = null
            ..clientForTest = null
            ..chats = const [];
          await client.dispose();
        });

        expect(find.byType(TextField), findsOneWidget);
        await tester.tap(find.byTooltip(s.chatStartNow));
        await tester.pump();
        expect(commands.single['kind'], 'start');
        expect(find.textContaining('${s.chatRunning} · '), findsOneWidget);
        await tester.tap(find.byTooltip(s.chatStop));
        await tester.pump();
        final unsupported = column == 'delivery_issue';
        final failed = errorCode != null && !unsupported;
        expect(
          find.byTooltip(s.chatStop),
          failed ? findsNothing : findsOneWidget,
        );
        expect(
          find.text(s.chatStopRequestFailed),
          failed ? findsOneWidget : findsNothing,
        );
        expect(commands, hasLength(2));
        final opening = commands.first['key'];
        final cancellation = commands.last;
        expect(cancellation['kind'], 'stop');
        expect(cancellation['data'], 'startup/$opening');
        expect(cancellation['delivery_issue'], 'startup');

        startSaved.complete();
        await tester.pumpAndSettle();
        if (failed) {
          expect(commands, hasLength(2));
        } else {
          expect(commands, hasLength(3));
          expect(commands.last['kind'], 'stop');
          expect(commands.last['data'], cancellation['data']);
          expect(commands.last, isNot(contains('delivery_issue')));
        }
        expect(retired, [if (errorCode == null) 'eq.${cancellation['key']}']);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    for (final outcome in ['finished', 'waiting', 'rejected']) {
      testWidgets(
        'Stop acknowledges the tap when the request outcome is $outcome',
        (tester) async {
          const id = 'stop-feedback';
          final accepted = outcome != 'rejected';
          final s = S.forCode('en');
          final feed = TalkFeed.held(id, const []);
          final agents = Agents.instance
            ..talksForTest = ((_) => feed)
            ..chats = [
              Chat(
                id: id,
                agent: 'codex',
                inChat: true,
                session: 'opened-session',
                state: ChatState.running,
                updatedAt: DateTime.now(),
              ),
            ];
          await pump(tester, 'en', const ChatScreen(chat: id));
          final saved = Completer<void>();
          final commands = <String>[];
          final client = (await tester.runAsync(
            () async => SupabaseClient(
              'https://example.invalid',
              'anon',
              authOptions: const AuthClientOptions(autoRefreshToken: false),
              httpClient: MockClient((request) async {
                expect(request.url.path, '/rest/v1/chat_in');
                commands.add(jsonDecode(request.body)['kind'] as String);
                await saved.future;
                return http.Response(
                  '',
                  accepted ? 201 : 400,
                  request: request,
                );
              }),
            ),
          ))!;
          agents.clientForTest = client;
          addTearDown(() async {
            agents
              ..talksForTest = null
              ..clientForTest = null
              ..chats = const [];
            await client.dispose();
          });

          final stop = find.byTooltip(s.chatInterrupt);
          await tester.tap(stop);
          await tester.pump();
          final button = find.ancestor(
            of: stop,
            matching: find.byType(InkWell),
          );
          bool disabled() => tester.widget<InkWell>(button.first).onTap == null;
          final working = find.textContaining('${s.chatRunning} · ');
          expect(working, findsOneWidget);
          expect(disabled(), isTrue);
          await tester.tap(stop, warnIfMissed: false);
          expect(commands, ['interrupt']);

          saved.complete();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          if (accepted) {
            expect(working, findsOneWidget);
            expect(disabled(), isTrue);
            expect(find.byType(SnackBar), findsNothing);
            expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
            expect(find.byIcon(Icons.schedule_rounded), findsNothing);
            await tester.enterText(find.byType(TextField), 'Next message');
            await tester.pump();
            expect(find.byTooltip(s.chatSendNow), findsOneWidget);
            await tester.enterText(find.byType(TextField), '');
            if (outcome == 'finished') {
              feed.state.value = 'your_turn';
              await tester.pump();
              expect(working, findsNothing);
              expect(
                find.textContaining('${s.agentWaiting} · '),
                findsOneWidget,
              );
              expect(stop, findsNothing);
              expect(find.byTooltip(s.chatSendNow), findsOneWidget);
            } else {
              await tester.pump(const Duration(seconds: 10));
              expect(working, findsOneWidget);
              expect(disabled(), isFalse);
            }
          } else {
            expect(find.text(s.chatStopRequestFailed), findsOneWidget);
            expect(disabled(), isFalse);
          }
          expect(commands, ['interrupt']);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    Future<void> openBegun(
      WidgetTester tester, {
      List<Map<String, dynamic>> items = const [],
      String id = 'begun-chat',
      String title = 'Begun chat',
      String state = 'running',
      List<String>? sent,
      FutureOr<bool> Function()? refuseSend,
      List<Attachment> files = const [],
      FutureOr<http.Response?> Function(http.Request)? respond,
      bool wide = false,
      bool acceptsFiles = false,
    }) async {
      final agents = Agents.instance;
      final now = DateTime.now().toIso8601String();
      final worker = {
        'id': 'w',
        'name': 'Desk',
        'seen_at': now,
        'agents': [
          {'id': 'codex', 'label': 'Codex', 'files': true, 'talks': true},
        ],
      };
      final row = {
        'id': id,
        'title': title,
        'agent': 'codex',
        if (acceptsFiles) 'worker_id': 'w',
        'mode': 'chat',
        'state': state,
        'prompt': 'Do it',
        'created_at': DateTime.now().toIso8601String(),
        'updated_at': DateTime.now().toIso8601String(),
      };
      final client = (await tester.runAsync(() async {
        final client = SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            if (respond != null) {
              final response = await respond(request);
              if (response != null) return response;
            }
            final table = request.url.pathSegments.last;
            if (table == 'chat_in' && request.method == 'POST') {
              sent?.add(jsonDecode(request.body)['data'] as String);
              if (await refuseSend?.call() == true) {
                return http.Response(
                  '{"message":"Unavailable"}',
                  503,
                  request: request,
                );
              }
            }
            return http.Response(
              jsonEncode(switch (table) {
                'chats' => [row],
                'chat_items' => items,
                'workers' when acceptsFiles => [worker],
                _ => [],
              }),
              200,
              request: request,
            );
          }),
        );
        if (files.isNotEmpty || acceptsFiles) {
          await client.auth.recoverSession(
            jsonEncode({
              'access_token': 'token',
              'token_type': 'bearer',
              'user': {'id': 'me'},
            }),
          );
        }
        return client;
      }))!;
      agents
        ..clientForTest = client
        ..chats = [Chat.fromJson(row)];
      if (acceptsFiles) agents.workers = [AgentWorker.fromJson(worker)];
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..chats = const [];
        await client.dispose();
      });
      await pump(
        tester,
        'en',
        ChatScreen(chat: id, files: files),
        wide: wide,
      );
      // Running, it shows a spinner that never settles.
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Finder saidInTalk(String text) =>
        find.descendant(of: find.byType(TalkView), matching: find.text(text));

    final draftField = find.byType(TextField);

    TextEditingController draftOf(WidgetTester tester) =>
        tester.widget<TextField>(draftField).controller!;

    Future<void> formatSelection(
      WidgetTester tester,
      String words,
      String action,
    ) async {
      final draft = draftOf(tester);
      final start = draft.text.indexOf(words);
      draft.selection = TextSelection(
        baseOffset: start,
        extentOffset: start + words.length,
      );
      final editable = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      editable.showToolbar();
      await tester.pump();
      final toolbar = tester.widget<AdaptiveTextSelectionToolbar>(
        find.byType(AdaptiveTextSelectionToolbar),
      );
      toolbar.buttonItems!
          .singleWhere((item) => item.label == action)
          .onPressed!();
      await tester.pump();
    }

    Future<void> sendDraft(WidgetTester tester) async {
      await tester.tap(find.byTooltip(S.forCode('en').chatSendNow));
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    final selectionRows = [
      {
        'id': 'a2',
        'seq': 3,
        'kind': 'text',
        'body': {'text': 'Last reply'},
      },
      {
        'id': 'a1',
        'seq': 2,
        'kind': 'text',
        'body': {'text': 'Keep this'},
      },
      {
        'id': 'u1',
        'seq': 1,
        'kind': 'user',
        'body': {'text': 'First message'},
      },
    ];

    testWidgets(
      'keyboard slides keep the message slivers and history in place',
      (tester) async {
        await openBegun(
          tester,
          id: 'keyboard-slide',
          items: [
            for (var i = 30; i > 0; i--)
              {
                'id': 'm$i',
                'seq': i,
                'kind': 'text',
                'body': {'text': 'Message $i'},
              },
          ],
        );
        await tester.showKeyboard(draftField);
        await tester.pump(const Duration(milliseconds: 300));
        final view = find.descendant(
          of: find.byType(TalkView),
          matching: find.byType(CustomScrollView),
        );
        CustomScrollView scroll() => tester.widget<CustomScrollView>(view);
        final transcript = scroll();
        final field = tester.getTopLeft(draftField).dy;
        final latest = saidInTalk('Message 30');
        final last = tester.getTopLeft(latest).dy;
        Future<void> slide(double height) async {
          tester.view.viewInsets = FakeViewPadding(
            bottom: height * tester.view.devicePixelRatio,
          );
          await tester.pump(const Duration(milliseconds: 8));
          expect(
            tester.getTopLeft(draftField).dy,
            closeTo(field - height, .01),
          );
          expect(scroll(), same(transcript));
        }

        for (final height in [20.1, 109.0, 269.9, 184.2, 37.8, 0.0]) {
          await slide(height);
          expect(tester.getTopLeft(latest).dy, closeTo(last - height, .01));
        }
        final position = transcript.controller!.position;
        position.jumpTo(position.maxScrollExtent - 420);
        await tester.pump();
        final message = saidInTalk('Message 20');
        final reading = tester.getTopLeft(message);
        final jump = find.byIcon(Icons.keyboard_arrow_down_rounded);
        final button = tester.getTopLeft(jump).dy;
        for (final height in [109.0, 269.9, 37.8, 0.0]) {
          await slide(height);
          expect(tester.getTopLeft(message), reading);
          expect(tester.getTopLeft(jump).dy, closeTo(button - height, .01));
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    Future<void> tapAction(WidgetTester tester, Finder target) async {
      await tester.tapAt(tester.getCenter(target));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
    }

    Future<void> pickMessages(WidgetTester tester) async {
      final s = S.forCode('en');
      await tester.longPress(saidInTalk('Last reply'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      expect(find.text(s.chatSelectedCount(1)), findsOneWidget);
      await tapAction(tester, saidInTalk('First message'));
      expect(find.text(s.chatSelectedCount(2)), findsOneWidget);
      expect(find.byTooltip(s.chatMore), findsNothing);
      expect(
        find.byWidgetPredicate((w) => w is MessageCheck && w.picked),
        findsNWidgets(2),
      );
      expect(
        find.byWidgetPredicate((w) => w is MessageCheck && !w.picked),
        findsOneWidget,
      );
    }

    testWidgets(
      'adjacent message highlights join behind the bubbles and fade separately',
      (tester) async {
        final saved = Look.current;
        addTearDown(() => Look.current = saved);
        const tint = Color(0x653a738e);
        Look.current = Look.defaults.withColour(
          Surface.messageSelection,
          Brightness.dark,
          tint,
        );
        await openBegun(tester, id: 'message-highlight', items: selectionRows);
        final selected = find.descendant(
          of: find.byType(TalkView),
          matching: find.byWidgetPredicate(
            (w) => w is ColoredBox && w.color == tint,
          ),
        );
        expect(selected, findsNothing);
        await tester.longPress(saidInTalk('First message'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));
        expect(selected, findsOneWidget);
        await tapAction(tester, saidInTalk('Keep this'));
        expect(selected, findsNWidgets(2));
        Rect band(String words) => tester.getRect(
          find.ancestor(of: saidInTalk(words), matching: selected),
        );
        final first = band('First message');
        final next = band('Keep this');
        expect(first.bottom, next.top);
        expect(first.width, tester.getSize(find.byType(TalkView)).width);
        expect(next.width, first.width);
        await tester.tapAt(Offset(20, next.center.dy));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        final fading = find.ancestor(
          of: saidInTalk('Keep this'),
          matching: find.byWidgetPredicate(
            (w) => w is ColoredBox && w.color.withValues(alpha: tint.a) == tint,
          ),
        );
        expect(
          tester.widget<ColoredBox>(fading).color.a,
          inExclusiveRange(0, tint.a),
        );
        expect(selected, findsOneWidget);
        expect(band('First message'), first);
        await tester.pump(const Duration(milliseconds: 160));
        expect(selected, findsOneWidget);
        await tapAction(tester, find.byTooltip(S.forCode('en').cancel));
        expect(selected, findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    for (final reduced in [false, true]) {
      testWidgets(
        'selection islands and checks move together (reduced $reduced)',
        (tester) async {
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              FakeAccessibilityFeatures(disableAnimations: reduced);
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
          final s = S.forCode('en');
          await openBegun(
            tester,
            id: 'selection-motion-$reduced',
            items: selectionRows,
          );
          Rect island(Finder child) => tester.getRect(
            find.ancestor(of: child, matching: find.byType(Island)),
          );
          final reply = saidInTalk('Last reply');
          final bubble = find.ancestor(
            of: reply,
            matching: find.byWidgetPredicate(
              (w) => w is SurfaceBox && w.surface == Surface.chatCards,
            ),
          );
          final before = tester.getRect(bubble);
          final normal = island(find.byTooltip(s.chatMore));
          await tester.longPress(reply);
          await tester.pump();
          final cancel = find.byTooltip(s.cancel);
          final copy = find.byTooltip(s.chatCopy);
          double? midway;
          if (!reduced) {
            await tester.pump(const Duration(milliseconds: 60));
            expect(island(copy).width, inExclusiveRange(normal.width, 126));
            midway = tester.getRect(bubble).left;
            await tester.pump(const Duration(milliseconds: 160));
          }
          final close = island(cancel);
          final count = island(find.text(s.chatSelectedCount(1)));
          final actions = island(copy);
          expect(close.size, const Size.square(48));
          expect(count.left - close.right, closeTo(6, 0.01));
          expect(actions.left - count.right, closeTo(6, 0.01));
          expect(actions.size, const Size(126, 48));
          expect(
            tester
                .widgetList<MessageActionIcon>(find.byType(MessageActionIcon))
                .map((w) => w.glyph),
            MessageGlyph.values,
          );
          final check = find.byWidgetPredicate(
            (w) => w is MessageCheck && w.picked,
          );
          final mark = tester.getRect(check);
          final after = tester.getRect(bubble);
          if (!reduced) {
            expect(midway, inExclusiveRange(before.left, after.left));
          }
          expect(mark.size, const Size.square(21));
          expect(mark.center.dx, 20);
          expect(after.bottom - mark.center.dy, closeTo(18, 0.01));
          expect(after.left, greaterThan(mark.right));
          expect(after.size, before.size);
          expect(find.byType(MessageCheck), findsNWidgets(3));
          await tester.tap(cancel);
          await tester.pump();
          if (!reduced) {
            await tester.pump(const Duration(milliseconds: 60));
            expect(
              tester.getRect(bubble).left,
              inExclusiveRange(before.left, after.left),
            );
            expect(
              island(find.byTooltip(s.chatMore)).width,
              inExclusiveRange(normal.width, 126),
            );
            await tester.pump(const Duration(milliseconds: 160));
          }
          expect(find.byType(MessageCheck), findsNothing);
          expect(tester.getRect(bubble), before);
          expect(island(find.byTooltip(s.chatMore)), normal);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    for (final wide in [false, true]) {
      testWidgets(
        'holding a message selects it and tapping still opens its menu (wide $wide)',
        (tester) async {
          final s = S.forCode('en');
          final kind = wide ? PointerDeviceKind.mouse : PointerDeviceKind.touch;
          await openBegun(
            tester,
            id: 'hold-$wide',
            items: selectionRows,
            wide: wide,
          );
          final incoming = saidInTalk('Last reply');
          final outgoing = saidInTalk('First message');
          await tester.longPress(incoming, kind: kind);
          await tester.pump();
          expect(find.text(s.chatSelectedCount(1)), findsOneWidget);
          expect(find.text(s.select), findsNothing);
          expect(find.byTooltip(s.chatCopy), findsOneWidget);
          expect(find.byTooltip(s.chatReply), findsOneWidget);
          expect(find.byTooltip(s.delete), findsOneWidget);
          await tapAction(tester, outgoing);
          expect(find.text(s.chatSelectedCount(2)), findsOneWidget);
          await tester.longPressAt(tester.getCenter(incoming), kind: kind);
          await tester.pump();
          expect(find.text(s.chatSelectedCount(1)), findsOneWidget);
          await tapAction(tester, outgoing);
          expect(find.byTooltip(s.chatMore), findsOneWidget);
          await tester.longPress(outgoing, kind: kind);
          await tester.pump();
          expect(find.text(s.chatSelectedCount(1)), findsOneWidget);
          await tapAction(tester, outgoing);
          await tapAction(tester, incoming);
          expect(find.text(s.select), findsNothing);
          expect(find.text(s.chatCopy), findsOneWidget);
          expect(find.text(s.chatReply), findsOneWidget);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant.only(
          wide ? TargetPlatform.linux : TargetPlatform.android,
        ),
      );

      testWidgets(
        'message selection copies and quotes in order (wide $wide)',
        (tester) async {
          final s = S.forCode('en');
          final id = 'select-$wide';
          await openBegun(tester, id: id, items: selectionRows, wide: wide);
          final messenger = tester.binding.defaultBinaryMessenger;
          String? copied;
          messenger.setMockMethodCallHandler(SystemChannels.platform, (
            call,
          ) async {
            if (call.method == 'Clipboard.setData') {
              copied = call.arguments['text'] as String;
            }
            return null;
          });
          addTearDown(
            () => messenger.setMockMethodCallHandler(
              SystemChannels.platform,
              null,
            ),
          );
          await tester.enterText(draftField, 'Still writing');
          await pickMessages(tester);
          final copy = find.byTooltip(s.chatCopy);
          final island = find.ancestor(of: copy, matching: find.byType(Island));
          expect(island, findsOneWidget);
          expect(
            find.descendant(of: island, matching: find.byTooltip(s.chatReply)),
            findsOneWidget,
          );
          expect(
            find.descendant(of: island, matching: find.byTooltip(s.delete)),
            findsOneWidget,
          );
          await tapAction(tester, copy);
          const ordered = 'First message\n\nLast reply';
          expect(copied, ordered);
          expect(find.byTooltip(s.chatMore), findsOneWidget);
          ScaffoldMessenger.of(
            tester.element(draftField),
          ).removeCurrentSnackBar();
          await pickMessages(tester);
          await tapAction(tester, find.byTooltip(s.chatReply));
          expect(Agents.instance.replyDraftOf(id).value?.text, ordered);
          expect(draftOf(tester).text, 'Still writing');
          await pickMessages(tester);
          await tapAction(tester, saidInTalk('Last reply'));
          expect(find.text(s.chatSelectedCount(1)), findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pump();
          expect(find.byTooltip(s.chatMore), findsOneWidget);
          expect(draftOf(tester).text, 'Still writing');
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant.only(
          wide ? TargetPlatform.linux : TargetPlatform.android,
        ),
      );
    }

    testWidgets(
      'one tool bubble selects, copies, quotes and deletes the whole run',
      (tester) async {
        final s = S.forCode('en');
        const id = 'tool-selection';
        final requests = <Object?>[];
        await openBegun(
          tester,
          id: id,
          items: [
            {...selectionRows.first, 'seq': 6},
            for (final name in ['Edit', 'Read'])
              {
                'id': name,
                'seq': name == 'Edit' ? 5 : 4,
                'kind': 'tool',
                'body': {
                  'name': name,
                  'line': '$name file',
                  'output': 'private',
                  'done': true,
                },
              },
            {
              'id': 'thinking',
              'seq': 3,
              'kind': 'thinking',
              'body': {'text': 'plan'},
            },
            ...selectionRows.skip(1),
          ],
          respond: (request) {
            if (!request.url.path.endsWith('/rpc/delete_chat_messages')) {
              return null;
            }
            requests.add(jsonDecode(request.body));
            return http.Response('', 204, request: request);
          },
        );
        final messenger = tester.binding.defaultBinaryMessenger;
        String? copied;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied = call.arguments['text'] as String;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );

        final header = saidInTalk('Ran 2 tools');
        final last = saidInTalk('Last reply');
        Rect frame(Finder child) => tester.getRect(
          find.ancestor(of: child, matching: find.byType(ChatBubbleFrame)),
        );
        final before = frame(saidInTalk('Keep this'));
        expect(frame(header).left, before.left);
        expect(frame(header).top - before.bottom, closeTo(2, .01));
        expect(frame(last).top - frame(header).bottom, closeTo(2, .01));

        Future<void> select(Finder target) async {
          await tester.longPress(target);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 320));
          expect(find.text(s.chatSelectedCount(1)), findsOneWidget);
          expect(
            find.byWidgetPredicate((w) => w is MessageCheck && w.picked),
            findsOneWidget,
          );
        }

        await select(header);
        expect(saidInTalk('Edit file'), findsNothing);
        await tapAction(tester, last);
        await tapAction(tester, find.byTooltip(s.chatCopy));
        const summary = 'Ran 2 tools · Read · Edit';
        expect(copied, '$summary\n\nLast reply');
        ScaffoldMessenger.of(
          tester.element(draftField),
        ).removeCurrentSnackBar();
        await tapAction(tester, header);
        final edit = saidInTalk('Edit file');
        expect(frame(edit).left, frame(header).left);
        expect(frame(edit).top, frame(saidInTalk('Read file')).bottom);
        await select(edit);
        await tapAction(tester, find.byTooltip(s.chatReply));
        final reply = Agents.instance.replyDraftOf(id).value;
        expect(reply?.text, summary);
        expect(reply?.target.id, 'thinking');

        await select(header);
        await tapAction(tester, find.byTooltip(s.delete));
        expect(find.text(s.deleteMessagesQuestion(1)), findsOneWidget);
        await tapAction(tester, find.widgetWithText(FilledButton, s.delete));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
        expect(requests.single, {
          'p_chat': id,
          'p_ids': ['thinking', 'Read', 'Edit'],
        });
        await tester.pumpAndSettle();
        expect(header, findsNothing);
        expect(edit, findsNothing);
        expect(last, findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('swiping a folded or expanded run quotes only its summary', (
      tester,
    ) async {
      const id = 'swipe-run';
      await openBegun(
        tester,
        id: id,
        items: [
          selectionRows.first,
          for (final n in [2, 1])
            {
              'id': 'tool$n',
              'seq': n,
              'kind': 'tool',
              'body': {
                'name': 'Read',
                'line': 'file $n',
                'output': 'private',
                'done': true,
              },
            },
        ],
      );
      final quote = Agents.instance.replyDraftOf(id);
      final header = saidInTalk('Ran 2 tools');
      Rect frame(Finder child) => tester.getRect(
        find.ancestor(of: child, matching: find.byType(ChatBubbleFrame)),
      );
      for (final expanded in [false, true]) {
        if (expanded) await tapAction(tester, header);
        final target = expanded ? saidInTalk('file 2') : header;
        final before = frame(header).expandToInclude(frame(target));
        final drag = await tester.startGesture(tester.getCenter(target));
        await drag.moveBy(const Offset(-60, 0));
        await tester.pump();
        expect(frame(header).left, closeTo(before.left - 60, .1));
        expect(frame(target).left, frame(header).left);
        expect(
          tester.getCenter(find.byIcon(Icons.reply_rounded)).dy,
          closeTo(before.center.dy, .01),
        );
        expect(quote.value, isNull);
        await drag.up();
        await tester.pump();
        expect(quote.value?.text, 'Ran 2 tools · Read ×2');
        expect(quote.value?.target.id, 'tool1');
        quote.value = null;
        await tester.pump(const Duration(milliseconds: 300));
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a running tool bubble can be selected but cannot be deleted', (
      tester,
    ) async {
      final s = S.forCode('en');
      await openBegun(
        tester,
        id: 'tool-running',
        items: [
          for (final n in [2, 1])
            {
              'id': 't$n',
              'seq': n,
              'kind': 'tool',
              'body': {'name': 'Read', 'done': n == 1},
            },
        ],
      );
      await tester.longPress(saidInTalk('Running 2 tools'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      expect(find.text(s.chatSelectedCount(1)), findsOneWidget);
      await tapAction(tester, find.byTooltip(s.delete));
      expect(find.text(s.deleteMessagesQuestion(1)), findsNothing);
      expect(find.text(s.chatSelectedCount(1)), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('select, quote and withdraw messages before Start', (
      tester,
    ) async {
      final s = S.forCode('en');
      const id = 'select-before-start';
      final requests = <Object?>[];
      await openBegun(
        tester,
        id: id,
        state: 'waiting',
        title: '',
        respond: (request) {
          if (request.url.path.endsWith('/chat_in')) {
            return http.Response(
              jsonEncode([
                {'key': 'a', 'data': 'Revised', 'edit_version': 2},
                {'key': 'b', 'data': 'Keep this'},
              ]),
              200,
              request: request,
            );
          }
          if (!request.url.path.endsWith('/rpc/delete_queued_messages')) {
            return null;
          }
          requests.add(jsonDecode(request.body));
          return http.Response(
            '{"prompt":"","preface":null,"first_message_excerpt":"Keep this"}',
            200,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        },
      );
      final agents = Agents.instance;
      await tester.pumpAndSettle();
      await tester.longPress(saidInTalk('Revised'));
      await tester.pumpAndSettle();
      await tapAction(tester, saidInTalk('Do it'));
      expect(find.text(s.chatSelectedCount(2)), findsOneWidget);
      expect(find.byTooltip(s.chatCopy), findsOneWidget);
      await tapAction(tester, find.byTooltip(s.chatReply));
      expect(agents.replyDraftOf(id).value?.text, 'Do it\n\nRevised');
      agents.replyDraftOf(id).value = null;
      await tester.pumpAndSettle();
      await tester.longPress(saidInTalk('Do it'));
      await tester.pumpAndSettle();
      await tapAction(tester, saidInTalk('Revised'));
      await tapAction(tester, find.byTooltip(s.delete));
      expect(find.text(s.deleteMessagesQuestion(2)), findsOneWidget);
      expect(requests, isEmpty);
      await tapAction(tester, find.widgetWithText(FilledButton, s.delete));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();
      expect(requests.single, {
        'p_chat': id,
        'p_opening': {'prompt': 'Do it', 'preface': null, 'keys': []},
        'p_lines': [
          {'key': 'a', 'data': 'Revised', 'version': 2},
        ],
        'p_ids': [],
      });
      expect(agents.chat(id)?.name, 'Keep this');
      expect(saidInTalk('Do it'), findsNothing);
      expect(saidInTalk('Revised'), findsNothing);
      expect(saidInTalk('Keep this'), findsOneWidget);
      expect(find.byKey(const ValueKey('heldStart')), findsOneWidget);
      expect(find.byTooltip(s.chatMore), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'deletion asks first, keeps selection on failure and removes only selected IDs',
      (tester) async {
        final s = S.forCode('en');
        final requests = <Object?>[];
        await openBegun(
          tester,
          id: 'selection-delete',
          items: selectionRows,
          respond: (request) {
            if (!request.url.path.endsWith('/rpc/delete_chat_messages')) {
              return null;
            }
            requests.add(jsonDecode(request.body));
            if (requests.length == 1) {
              return http.Response(
                '{"message":"Unavailable"}',
                400,
                request: request,
              );
            }
            return http.Response('', 204, request: request);
          },
        );
        await pickMessages(tester);
        await tapAction(tester, find.byTooltip(s.delete));
        expect(find.text(s.deleteMessagesQuestion(2)), findsOneWidget);
        await tapAction(tester, find.text(s.cancel));
        expect(requests, isEmpty);
        for (var attempt = 1; attempt <= 2; attempt++) {
          expect(find.text(s.chatSelectedCount(2)), findsOneWidget);
          await tapAction(tester, find.byTooltip(s.delete));
          await tester.tap(find.widgetWithText(FilledButton, s.delete));
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
          expect(requests, hasLength(attempt));
          expect(requests.last, {
            'p_chat': 'selection-delete',
            'p_ids': ['u1', 'a2'],
          });
          if (attempt == 1) {
            expect(find.text(s.deleteMessagesFailed), findsOneWidget);
            expect(saidInTalk('First message'), findsOneWidget);
            await tester.pump(const Duration(milliseconds: 320));
          }
        }
        await tester.pump(const Duration(milliseconds: 80));
        for (final text in ['First message', 'Last reply']) {
          expect(saidInTalk(text), findsOneWidget);
          expect(saidInTalk(text).hitTestable(), findsNothing);
        }
        await tester.pumpAndSettle();
        expect(saidInTalk('First message'), findsNothing);
        expect(saidInTalk('Last reply'), findsNothing);
        expect(saidInTalk('Keep this'), findsOneWidget);
        expect(find.byTooltip(s.chatMore), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('a right swipe never quotes either side of the chat', (
      tester,
    ) async {
      const id = 'right-swipe';
      await openBegun(tester, id: id, items: selectionRows);
      await tester.enterText(draftField, 'Keep writing');
      await tester.pump();
      final quote = Agents.instance.replyDraftOf(id);
      for (final text in ['Last reply', 'First message']) {
        await tester.drag(saidInTalk(text), const Offset(80, 0));
        await tester.pump();
        expect(quote.value, isNull);
        expect(draftOf(tester).text, 'Keep writing');
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('Reply arrows share ink while the swipe has its own circle', (
      tester,
    ) async {
      final saved = Look.current;
      addTearDown(() => Look.current = saved);
      const ink = Color(0xFF235742);
      const circle = Color(0xFFDEFAEE);
      Look.current = Look.defaults
          .withColour(Surface.replyIcon, Brightness.dark, ink)
          .withColour(Surface.replyCircle, Brightness.dark, circle);
      const id = 'reply-colours';
      await openBegun(tester, id: id, items: selectionRows);
      final message = saidInTalk('Last reply');
      final arrow = find.byIcon(Icons.reply_rounded);
      final finger = await tester.startGesture(tester.getCenter(message));
      await finger.moveBy(const Offset(-60, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<Icon>(arrow).color, ink);
      final disk = find.descendant(
        of: find.byType(ChatReplyIndicator),
        matching: find.byType(CustomPaint),
      );
      expect(
        disk,
        paints
          ..circle(color: circle)
          ..circle(style: PaintingStyle.stroke),
      );
      await finger.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      expect(tester.widget<Icon>(arrow).color, ink);
      Agents.instance.replyDraftOf(id).value = null;
      await tester.pump();
      await tapAction(tester, message);
      expect(tester.widget<Icon>(arrow).color, ink);
      await tapAction(tester, find.text('Reply'));
      Agents.instance.replyDraftOf(id).value = null;
      await tester.pump();
      await pickMessages(tester);
      final action = find.byWidgetPredicate(
        (w) => w is MessageActionIcon && w.glyph == MessageGlyph.reply,
      );
      expect(IconTheme.of(tester.element(action)).color, ink);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a gradual left swipe tracks the finger at phone touch slop', (
      tester,
    ) async {
      const id = 'gradual-swipe';
      // At 3x density the route starts dragging after 8 logical pixels.
      tester.view.gestureSettings = const GestureSettings(
        physicalTouchSlop: 24,
      );
      const words = 'A message that wraps across several lines in the chat.';
      await openBegun(
        tester,
        id: id,
        items: [
          {
            'id': 'a1',
            'seq': 1,
            'kind': 'text',
            'body': {'text': words},
          },
        ],
      );
      final quote = Agents.instance.replyDraftOf(id);
      final messenger = tester.binding.defaultBinaryMessenger;
      const impact = 'HapticFeedbackType.heavyImpact';
      final vibrations = <Object?>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          vibrations.add(call.arguments);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final message = saidInTalk(words);
      final center = tester.getCenter(message);
      final start = tester.getRect(message).topCenter + const Offset(0, 10);
      final finger = await tester.startGesture(start);

      Future<double> pull(double distance) async {
        await finger.moveTo(start - Offset(distance, 0));
        await tester.pump(const Duration(milliseconds: 16));
        return center.dx - tester.getCenter(message).dx;
      }

      expect(await pull(6), 0);
      expect(await pull(11), closeTo(11, 0.1));
      expect(await pull(26), closeTo(26, 0.1));
      final bubble = find.ancestor(
        of: message,
        matching: find.byType(ChatBubbleFrame),
      );
      final arrow = find.byIcon(Icons.reply_rounded);
      final disk = find.descendant(
        of: find.byType(ChatReplyIndicator),
        matching: find.byType(CustomPaint),
      );
      void expectRipple() {
        expect(disk, paintsExactlyCountTimes(#drawCircle, 2));
        expect(
          disk,
          paints
            ..circle(color: AppColors.accent)
            ..circle(style: PaintingStyle.stroke),
        );
      }

      expect(tester.getCenter(arrow).dy, tester.getCenter(bubble).dy);
      expect(await pull(39), closeTo(39, .1));
      expect(vibrations, isEmpty);
      expect(disk, paintsExactlyCountTimes(#drawCircle, 1));
      expect(await pull(40), closeTo(40, .1));
      expect(vibrations, [impact]);
      await tester.pump(const Duration(milliseconds: 100));
      expectRipple();
      expect(await pull(64), closeTo(64, .1));
      expect(await pull(96), inExclusiveRange(80, 96));
      expect(await pull(60), closeTo(60, .1));
      expect(tester.getCenter(arrow).dy, tester.getCenter(bubble).dy);
      expect(vibrations, [impact]);
      await tester.pump(const Duration(milliseconds: 400));
      expect(disk, paintsExactlyCountTimes(#drawCircle, 1));
      expect(disk, paints..circle(radius: 15, color: AppColors.accent));

      // Keep the finger down through a partial retreat and a full one.
      expect(await pull(26), closeTo(26, .1));
      expect(disk, paints..circle(color: AppColors.darkField));
      expect(vibrations, [impact]);
      await pull(45);
      expect(vibrations, [impact, impact]);
      await tester.pump(const Duration(milliseconds: 100));
      expectRipple();
      expect(await pull(6), closeTo(6, .1));
      expect(await pull(0), 0);
      expect(arrow, findsNothing);
      await pull(39);
      expect(vibrations, [impact, impact]);
      await pull(40);
      expect(vibrations, [impact, impact, impact]);
      expect(quote.value, isNull);
      await finger.up();
      await tester.pump();
      expect(quote.value?.text, words);
      expect(vibrations, [impact, impact, impact]);
      await tester.pump(const Duration(milliseconds: 50));
      expect(center.dx - tester.getCenter(message).dx, inExclusiveRange(0, 30));
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.getCenter(message).dx, center.dx);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final wide in [false, true]) {
      testWidgets(
        'swiping beside a bubble replies across the ${wide ? "wide" : "phone"} row',
        (tester) async {
          const id = 'reply-beside';
          await openBegun(tester, id: id, items: selectionRows, wide: wide);
          final quote = Agents.instance.replyDraftOf(id);
          for (final words in ['Last reply', 'First message']) {
            final bubble = find.ancestor(
              of: saidInTalk(words),
              matching: find.byType(ChatBubbleFrame),
            );
            final frame = tester.getRect(bubble);
            final pane = tester.getRect(find.byType(TalkView));
            final start = Offset(
              frame.center.dx < pane.center.dx
                  ? pane.right - 8
                  : pane.left + 64,
              frame.center.dy,
            );
            expect(frame.contains(start), isFalse);
            await tester.dragFrom(start, const Offset(-60, 0));
            await tester.pump();
            expect(quote.value?.text, words);
            await tester.pump(const Duration(milliseconds: 300));
          }
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant.only(
          wide ? TargetPlatform.linux : TargetPlatform.android,
        ),
      );
    }

    testWidgets('a short left flick replies but pulling back cancels', (
      tester,
    ) async {
      const id = 'reply-flick';
      await openBegun(tester, id: id, items: selectionRows);
      final quote = Agents.instance.replyDraftOf(id);
      final message = saidInTalk('First message');
      final center = tester.getCenter(message);
      final drag = await tester.startGesture(center);
      await drag.moveBy(const Offset(-80, 0));
      await tester.pump();
      final first = tester.getCenter(message).dx;
      await drag.moveBy(const Offset(-40, 0));
      await tester.pump();
      expect(first - tester.getCenter(message).dx, inExclusiveRange(0, 40));
      await drag.moveTo(center - const Offset(12, 0));
      await drag.up();
      await tester.pump();
      expect(quote.value, isNull);

      final flick = await tester.startGesture(center);
      for (var i = 1; i <= 4; i++) {
        await flick.moveBy(
          const Offset(-7, 1),
          timeStamp: Duration(milliseconds: 8 * i),
        );
        await tester.pump(const Duration(milliseconds: 8));
      }
      await flick.up(timeStamp: const Duration(milliseconds: 40));
      await tester.pump();
      expect(quote.value?.text, 'First message');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a left swipe quotes the message and keeps the draft', (
      tester,
    ) async {
      const id = 'swipe-to-reply';
      const incoming = 'Which option should I use?';
      const outgoing = 'Show me the options';
      const draft = 'Use the second option.';
      final sent = <String>[];
      await openBegun(
        tester,
        id: id,
        sent: sent,
        items: [
          {
            'id': 'u1',
            'seq': 1,
            'kind': 'user',
            'body': {'text': outgoing},
          },
          {
            'id': 'a1',
            'seq': 2,
            'kind': 'text',
            'body': {'text': incoming},
          },
          {
            'id': 'a2',
            'seq': 3,
            'kind': 'text',
            'body': {'text': '```\n${'long line ' * 20}\n```'},
          },
        ],
      );
      final quote = Agents.instance.replyDraftOf(id);
      final agent = saidInTalk(incoming);
      final center = tester.getCenter(agent);
      final code = find.byWidgetPredicate(
        (widget) =>
            widget is SingleChildScrollView &&
            widget.scrollDirection == Axis.horizontal,
      );
      final codeScroll = tester.state<ScrollableState>(
        find.descendant(of: code, matching: find.byType(Scrollable)),
      );
      await tester.drag(code, const Offset(-100, 0));
      await tester.pump();
      expect(codeScroll.position.pixels, greaterThan(0));
      expect(quote.value, isNull);

      await tester.drag(agent, const Offset(-32, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(quote.value, isNull);

      final cancelled = await tester.startGesture(center);
      await cancelled.moveBy(const Offset(-80, 0));
      await tester.pump();
      expect(tester.getCenter(agent).dx, lessThan(center.dx));
      expect(quote.value, isNull);
      await cancelled.cancel();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(quote.value, isNull);
      expect(tester.getCenter(agent).dx, center.dx);

      await tester.enterText(draftField, draft);
      await tester.drag(saidInTalk(outgoing), const Offset(-80, 0));
      await tester.pump();
      expect(quote.value?.text, outgoing);
      expect(draftOf(tester).text, draft);

      tester.widget<TextField>(draftField).focusNode!.unfocus();
      await tester.pump();
      await tester.drag(agent, const Offset(-80, 0));
      await tester.pump();
      expect(quote.value?.text, incoming);
      expect(draftOf(tester).text, draft);
      expect(tester.widget<TextField>(draftField).focusNode!.hasFocus, isTrue);
      await sendDraft(tester);
      expect(sent, ['> $incoming\n\n$draft']);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'a legacy agent bubble can be quoted, canceled and sent again',
      (tester) async {
        final s = S.forCode('en');
        final sent = <String>[];
        var refuseSend = true;
        final at = DateTime.now().toIso8601String();
        const question = 'Which option should I use?';
        const response = 'Use the second option.';
        await openBegun(
          tester,
          id: 'reply-to-agent',
          sent: sent,
          refuseSend: () => refuseSend,
          items: [
            {
              'id': 'u1',
              'seq': 1,
              'kind': 'user',
              'at': at,
              'body': {'text': 'Show me the options'},
            },
            {
              'id': 'a1',
              'seq': 2,
              'kind': 'text',
              'at': at,
              'body': {'text': '$question\nI found three.'},
            },
          ],
        );
        final agent = saidInTalk('$question\nI found three.');
        final outgoing = saidInTalk('Show me the options');
        final incomingBubble = find.ancestor(
          of: agent,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is SurfaceBox && widget.surface == Surface.chatCards,
          ),
        );
        final outgoingBubble = find.ancestor(
          of: outgoing,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is SurfaceBox && widget.surface == Surface.bubble,
          ),
        );
        expect(incomingBubble, findsOneWidget);
        expect(outgoingBubble, findsOneWidget);
        expect(
          tester.getRect(incomingBubble).left,
          lessThan(tester.getRect(outgoingBubble).left),
        );

        tester.view.viewInsets = FakeViewPadding(
          bottom: 180 * tester.view.devicePixelRatio,
        );
        addTearDown(tester.view.resetViewInsets);

        Future<void> reply() async {
          await tester.tap(agent);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          expect(find.text(s.chatCopy), findsOneWidget);
          expect(tester.testTextInput.isVisible, isTrue);
          expect(
            tester.widget<TextField>(draftField).focusNode!.hasFocus,
            isTrue,
          );
          await tester.tap(find.text(s.chatReply));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          expect(find.text(question), findsOneWidget);
          expect(
            tester.widget<TextField>(draftField).focusNode!.hasFocus,
            isTrue,
          );
        }

        await tester.enterText(draftField, response);
        await reply();
        await tester.tap(find.text(question));
        await tester.pump();
        expect(find.byKey(const ValueKey(('reply', 'a1'))), findsOneWidget);
        expect(draftOf(tester).text, response);
        final cancel = MaterialLocalizations.of(
          tester.element(draftField),
        ).cancelButtonLabel;
        await tester.tap(find.byTooltip(cancel));
        await tester.pump();
        expect(find.text(question), findsNothing);
        expect(draftOf(tester).text, response);

        await reply();
        const delivery = '> $question\n> I found three.\n\n$response';
        await sendDraft(tester);
        expect(sent, [delivery]);
        expect(find.text(s.chatSendFailed), findsOneWidget);
        expect(find.text(question), findsOneWidget);
        expect(draftOf(tester).text, response);
        ScaffoldMessenger.of(tester.element(draftField)).hideCurrentSnackBar();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        refuseSend = false;
        await sendDraft(tester);
        expect(sent, [delivery, delivery]);
        expect(draftOf(tester).text, isEmpty);
        expect(find.text(s.chatReply), findsNothing);
        expect(saidInTalk(response), findsOneWidget);
        expect(saidInTalk('$question\nI found three.'), findsNWidgets(2));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('a delayed reply failure keeps the newer quote and draft', (
      tester,
    ) async {
      final s = S.forCode('en');
      final failure = Completer<bool>();
      final sent = <String>[];
      var firstSend = true;
      const a = 'Question about the first file';
      const b = 'Question about the second file';
      const answerA = 'Use the old version.';
      const answerB = 'Use the new version.';
      await openBegun(
        tester,
        id: 'delayed-reply-failure',
        sent: sent,
        refuseSend: () {
          if (!firstSend) return false;
          firstSend = false;
          return failure.future;
        },
        items: [
          for (final (i, question) in [a, b].indexed)
            {
              'id': 'question-$i',
              'seq': i + 1,
              'kind': 'text',
              'body': {'text': question},
            },
        ],
      );

      Future<void> replyTo(String question, String answer) async {
        await tester.tap(saidInTalk(question));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.text(s.chatReply));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.enterText(draftField, answer);
        await tester.pump();
      }

      await replyTo(a, answerA);
      await sendDraft(tester);
      const first = '> $a\n\n$answerA';
      const second = '> $b\n\n$answerB';
      expect(sent, [first]);

      await replyTo(b, answerB);
      await tester.runAsync(() async {
        failure.complete(true);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
      expect(draftOf(tester).text, answerB);
      expect(
        Agents.instance.replyDraftOf('delayed-reply-failure').value?.text,
        b,
      );
      expect(find.text(answerA), findsOneWidget);
      expect(find.text(s.chatSendFailed), findsOneWidget);

      ScaffoldMessenger.of(tester.element(draftField)).hideCurrentSnackBar();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byTooltip(s.chatRetrySend));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      expect(sent, [first, first]);
      expect(find.byTooltip(s.chatRetrySend), findsNothing);
      expect(draftOf(tester).text, answerB);
      expect(
        Agents.instance.replyDraftOf('delayed-reply-failure').value?.text,
        b,
      );

      await sendDraft(tester);
      expect(sent, [first, first, second]);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final state in [ChatState.waiting, ChatState.idle]) {
      testWidgets(
        'reopening a chat during upload preserves files in ${state.name}',
        (tester) async {
          final id = 'upload-${state.name}';
          const files = [
            Attachment(
              file: 'video/a.mp4',
              name: 'a.mp4',
              mime: 'video/mp4',
              size: 5,
            ),
            Attachment(
              file: 'log/a.json',
              name: 'a.json',
              mime: 'application/json',
              size: 5,
            ),
          ];
          final attachments = Attachments.instance;
          final originalDir = attachments.dir;
          final temp = Directory.systemTemp.createTempSync('caldo_held_upload');
          attachments.dir = temp.path;
          addTearDown(() {
            attachments.dir = originalDir;
            temp.deleteSync(recursive: true);
          });
          for (final file in files) {
            attachments.fileOf(file)!
              ..createSync(recursive: true)
              ..writeAsStringSync('bytes');
          }

          final video = Completer<http.Response>();
          final log = Completer<http.Response>();
          final inbox = Completer<void>();
          final requests = <String>[];
          final started = {
            for (final key in ['video', 'log', 'chat_in'])
              key: Completer<void>(),
          };
          await openBegun(
            tester,
            id: id,
            state: state.name,
            files: files,
            acceptsFiles: true,
            respond: (request) {
              if (request.method == 'PATCH' &&
                  jsonDecode(request.body)['state'] == 'new') {
                requests.add('start');
                return http.Response(
                  jsonEncode([
                    {
                      'id': id,
                      'agent': 'codex',
                      'mode': 'chat',
                      'state': 'new',
                      'prompt': 'Do it',
                      'worker_id': 'w',
                      'updated_at': DateTime.now().toIso8601String(),
                    },
                  ]),
                  200,
                  request: request,
                );
              }
              if (request.method != 'POST') return null;
              final name = request.url.pathSegments.last;
              if (!started.containsKey(name)) return null;
              if (name == 'chat_in' && started[name]!.isCompleted) {
                requests.add(jsonDecode(request.body)['data'] as String);
                return http.Response('', 201, request: request);
              }
              requests.add(name);
              started[name]!.complete();
              return switch (name) {
                'video' => video.future,
                'log' => log.future,
                'chat_in' => inbox.future.then(
                  (_) => http.Response('', 201, request: request),
                ),
                _ => null,
              };
            },
          );
          final s = S.forCode('en');
          String? hint() =>
              tester.widget<TextField>(draftField).decoration!.hintText;

          ChatItem message() => tester
              .widget<TalkView>(find.byType(TalkView))
              .feed
              .items
              .singleWhere((item) => item.text == 'Recording');
          await tester.enterText(draftField, 'Recording');
          await tester.pump();
          await sendDraft(tester);
          Future<void> waitFor(String name) async {
            // The multipart body now reads multiple asynchronous file chunks.
            for (var i = 0; i < 250 && !started[name]!.isCompleted; i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 20)),
              );
              await tester.pump();
            }
            expect(started[name]!.isCompleted, isTrue);
            await tester.pump();
          }

          final progress = find.descendant(
            of: find.byType(ChatAttachments),
            matching: find.byType(CircularProgressIndicator),
          );
          void checkProgress(String file, String label) {
            expect(progress, findsOneWidget);
            expect(
              tester.widget<CircularProgressIndicator>(progress).semanticsLabel,
              label,
            );
            if (file == 'a.mp4') {
              expect(saidInTalk('5 B / 5 B'), findsNothing);
              expect(saidInTalk(s.chatConfirmingUpload), findsOneWidget);
              expect(
                tester.widget<CircularProgressIndicator>(progress).value,
                lessThan(1),
              );
              expect(
                tester.getCenter(progress),
                tester.getCenter(find.byIcon(Icons.close_rounded)),
              );
            } else {
              expect(
                tester.getCenter(progress).dy,
                closeTo(tester.getCenter(saidInTalk(file)).dy, 1),
              );
            }
            expect(
              find.textContaining('Uploading', findRichText: true),
              findsNothing,
            );
            expect(saidInTalk(s.chatSending), findsNothing);
          }

          await waitFor('video');
          expect(requests, ['video']);
          expect(hint(), s.chatMessage);
          checkProgress('a.mp4', s.chatConfirmingUpload);
          expect(tester.widget<TextField>(draftField).readOnly, isFalse);
          expect(find.byIcon(Icons.stop_rounded), findsNothing);
          final original = message();

          await tester.pumpWidget(const SizedBox.shrink());
          await pump(tester, 'en', ChatScreen(chat: id));
          expect(message().id, original.id);
          expect(message().at, original.at);
          expect(hint(), s.chatMessage);
          checkProgress('a.mp4', s.chatConfirmingUpload);
          expect(tester.widget<TextField>(draftField).readOnly, isFalse);
          for (final file in files) {
            expect(saidInTalk(file.name), findsOneWidget);
          }

          const followUp = 'Check both files';
          await tester.enterText(draftField, followUp);
          await tester.pump();
          await sendDraft(tester);
          expect(saidInTalk(followUp), findsOneWidget);
          expect(draftOf(tester).text, isEmpty);
          expect(requests, ['video']);
          if (state == ChatState.waiting) {
            await tester.tap(find.byKey(const ValueKey('heldStart')));
            await tester.pump();
            expect(find.byTooltip(s.chatStop), findsOneWidget);
            await tester.pumpWidget(const SizedBox.shrink());
            await pump(tester, 'en', ChatScreen(chat: id));
            expect(find.byKey(const ValueKey('heldStart')), findsNothing);
            expect(find.byTooltip(s.chatStop), findsOneWidget);
            expect(hint(), s.chatMessage);
            expect(message().id, original.id);
            checkProgress('a.mp4', s.chatConfirmingUpload);
            final chat = Agents.instance.chat(id)!;
            expect(chat.state, ChatState.waiting);
            expect(
              chatInfoLine(tester.element(draftField), chat).toPlainText(),
              contains(s.chatRunning),
            );
          }
          // The upload advances to the next file with no chat screen open.
          await tester.pumpWidget(const SizedBox.shrink());
          video.complete(http.Response('{"Key":"me/$id/video"}', 200));
          await waitFor('log');
          expect(requests, ['video', 'log']);
          await pump(tester, 'en', ChatScreen(chat: id));
          expect(hint(), s.chatMessage);
          checkProgress('a.json', s.chatUploading(2, 2));
          log.complete(http.Response('{"Key":"me/$id/log"}', 200));
          await waitFor('chat_in');
          expect(requests, ['video', 'log', 'chat_in']);
          expect(hint(), s.chatMessage);
          checkProgress('a.json', s.chatSending);
          expect(find.byTooltip(s.chatInterrupt), findsNothing);

          inbox.complete();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(Agents.instance.uploadOf(id, original.id), isNull);
          expect(progress, findsNothing);
          expect(Agents.instance.pendingStart(id), isNull);
          expect(saidInTalk(s.chatSending), findsNothing);
          expect(requests, [
            'video',
            'log',
            'chat_in',
            followUp,
            if (state == ChatState.waiting) 'start',
          ]);
          expect(message().id, original.id);
          if (state == ChatState.waiting) {
            expect(Agents.instance.chat(id)?.state, ChatState.asked);
          } else {
            expect(hint(), s.chatMessage);
            expect(find.byTooltip(s.chatInterrupt), findsOneWidget);
          }
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    for (final newer in [false, true]) {
      testWidgets(
        'Failed upload keeps files with their quote and caption (new draft: $newer)',
        (tester) async {
          final s = S.forCode('en');
          final id = 'delayed-attachment-reply-$newer';
          const a = 'Attach the first file';
          const b = 'Attach the second file';
          const caption = 'Here is the first file.';
          const attachment = Attachment(
            file: 'picked/example.txt',
            name: 'example.txt',
            mime: 'text/plain',
            size: 7,
          );
          final files = Attachments.instance;
          final originalDir = files.dir;
          final temp = Directory.systemTemp.createTempSync(
            'caldo_reply_upload',
          );
          files.dir = temp.path;
          final copy = files.fileOf(attachment)!
            ..createSync(recursive: true)
            ..writeAsStringSync('example');
          addTearDown(() {
            files.dir = originalDir;
            if (copy.existsSync()) copy.deleteSync();
            if (copy.parent.existsSync()) copy.parent.deleteSync();
            temp.deleteSync();
          });

          final uploads = [
            Completer<http.Response>(),
            Completer<http.Response>(),
          ];
          final started = [Completer<void>(), Completer<void>()];
          final deliveries = <Map<String, dynamic>>[];
          var attempts = 0;
          final storagePath = '/storage/v1/object/chat-files/me/$id/picked';
          await openBegun(
            tester,
            id: id,
            files: const [attachment],
            items: [
              for (final (i, question) in [a, b].indexed)
                {
                  'id': 'message-$i',
                  'seq': i + 1,
                  'kind': 'text',
                  'body': {'text': question},
                },
            ],
            respond: (request) {
              if (request.method == 'POST' && request.url.path == storagePath) {
                final i = attempts++;
                started[i].complete();
                return uploads[i].future;
              }
              if (request.method == 'POST' &&
                  request.url.path == '/rest/v1/chat_in') {
                deliveries.add(
                  jsonDecode(request.body) as Map<String, dynamic>,
                );
              }
              return null;
            },
          );

          Future<void> openMenu(String message) async {
            await tester.tap(saidInTalk(message));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 200));
          }

          await openMenu(a);
          await tester.tap(find.text(s.chatReply));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          await tester.enterText(draftField, caption);
          await tester.pump();
          final cancel = find.byTooltip(
            MaterialLocalizations.of(
              tester.element(draftField),
            ).cancelButtonLabel,
          );
          final cancelButton = find.ancestor(
            of: cancel,
            matching: find.byType(IconButton),
          );

          await sendDraft(tester);
          await tester.runAsync(
            () => started[0].future.timeout(const Duration(seconds: 5)),
          );
          expect(deliveries, isEmpty);
          expect(cancelButton, findsNothing);
          expect(
            find.descendant(
              of: find.byType(ChatComposer),
              matching: find.text(attachment.name),
            ),
            findsNothing,
          );
          expect(draftOf(tester).text, isEmpty);
          expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
          expect(find.byIcon(Icons.schedule_rounded), findsNothing);
          await openMenu(b);
          expect(find.text(s.chatCopy), findsOneWidget);
          expect(find.text(s.chatReply), findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          if (newer) {
            await tester.drag(saidInTalk(b), const Offset(-80, 0));
            await tester.pump();
            await tester.enterText(draftField, 'New caption');
            await tester.pump();
            expect(Agents.instance.replyDraftOf(id).value?.text, b);
          }

          await tester.runAsync(() async {
            uploads[0].complete(http.Response('{"message":"Refused"}', 403));
            await Future<void>.delayed(const Duration(milliseconds: 20));
          });
          await tester.pump();
          expect(find.text(s.chatFilesFailed(attachment.name)), findsOneWidget);
          expect(deliveries, isEmpty);
          expect(copy.existsSync(), isTrue);
          expect(
            find.text(attachment.name),
            newer ? findsNothing : findsOneWidget,
          );
          expect(draftOf(tester).text, newer ? 'New caption' : caption);
          expect(Agents.instance.replyDraftOf(id).value?.text, newer ? b : a);
          expect(cancelButton, findsNWidgets(newer ? 2 : 1));
          for (final button in tester.widgetList<IconButton>(cancelButton)) {
            expect(button.onPressed, isNotNull);
          }
          ScaffoldMessenger.of(
            tester.element(draftField),
          ).hideCurrentSnackBar();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));

          if (newer) {
            await tester.tap(find.byTooltip(s.chatRetrySend));
            await tester.pump();
          } else {
            await sendDraft(tester);
          }
          await tester.runAsync(
            () => started[1].future.timeout(const Duration(seconds: 5)),
          );
          await tester.runAsync(() async {
            uploads[1].complete(http.Response('{"Key":"me/$id/picked"}', 200));
            await Future<void>.delayed(const Duration(milliseconds: 20));
          });
          await tester.pump();
          expect(deliveries.single['data'], '> $a\n\n$caption');
          final target = ReplyTarget.fromId('u${deliveries.single['key']}');
          expect(target?.id, 'message-0');
          expect(target?.seq, 1);
          expect(deliveries.single['files'], [
            {
              'key': '$id/picked',
              'name': attachment.name,
              'mime': attachment.mime,
              'size': attachment.size,
            },
          ]);
          expect(find.byTooltip(s.delete), findsNothing);
          expect(draftOf(tester).text, newer ? 'New caption' : '');
          expect(
            Agents.instance.replyDraftOf(id).value?.text,
            newer ? b : null,
          );
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    testWidgets('a lost inbox receipt after upload warns before resending', (
      tester,
    ) async {
      const id = 'unconfirmed-attachment';
      const file = Attachment(
        file: 'picked/a.txt',
        name: 'a.txt',
        mime: 'text/plain',
        size: 5,
      );
      final attachments = Attachments.instance;
      final originalDir = attachments.dir;
      final temp = Directory.systemTemp.createTempSync('caldo_lost_receipt');
      attachments.dir = temp.path;
      addTearDown(() {
        attachments.dir = originalDir;
        temp.deleteSync(recursive: true);
      });
      final copy = attachments.fileOf(file)!
        ..createSync(recursive: true)
        ..writeAsStringSync('bytes');
      final requests = <String>[];
      final submitted = Completer<void>();
      await openBegun(
        tester,
        id: id,
        files: const [file],
        respond: (request) {
          if (request.method != 'POST') return null;
          final name = request.url.pathSegments.last;
          if (name == 'picked') {
            requests.add(name);
            return http.Response('{"Key":"me/$id/picked"}', 200);
          }
          if (name == 'chat_in') {
            requests.add(name);
            submitted.complete();
            throw http.ClientException('Lost receipt');
          }
          return null;
        },
      );
      await sendDraft(tester);
      await tester.runAsync(
        () => submitted.future.timeout(const Duration(seconds: 5)),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(requests, ['picked', 'chat_in']);
      expect(find.text(S.forCode('en').chatUnconfirmed), findsOneWidget);
      expect(copy.existsSync(), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'Linux clipboard images stage for Send and text still pastes normally',
      (tester) async {
        const id = 'linux-clipboard-chat';
        const channel = MethodChannel('caldo/attachments');
        const name = 'clipboard.png';
        final png = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAACgAAAAUCAIAAABwJOjsAAAAJElEQVR4nGMICW8YEMQwavGo'
          'xaMWj1o8avGoxaMWj1o8ciwGAOR0po4n7NN/AAAAAElFTkSuQmCC',
        );
        final temp = Directory.systemTemp.createTempSync('caldo_clipboard');
        final attachments = Attachments.instance;
        final previousDir = attachments.dir;
        attachments.dir = temp.path;
        File? copy;
        final messenger = tester.binding.defaultBinaryMessenger;
        addTearDown(() {
          messenger.setMockMethodCallHandler(channel, null);
          messenger.setMockMethodCallHandler(SystemChannels.platform, null);
          attachments.dir = previousDir;
          if (copy?.existsSync() == true) copy!.deleteSync();
          if (copy?.parent.existsSync() == true) copy!.parent.deleteSync();
          temp.deleteSync();
        });

        Map<String, Object>? clipboard = {'mime': 'image/png', 'bytes': png};
        var imageReads = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'readClipboardImage');
          expect(call.arguments, Agents.largestFile);
          imageReads++;
          return clipboard;
        });
        var textReads = 0;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method != 'Clipboard.getData') return null;
          textReads++;
          return {'text': ' plus text'};
        });

        final inbox = <Map<String, dynamic>>[];
        await openBegun(
          tester,
          id: id,
          wide: true,
          acceptsFiles: true,
          respond: (request) {
            if (request.method != 'POST') return null;
            final path = request.url.path;
            if (path.startsWith('/storage/v1/object/chat-files/me/$id/')) {
              return http.Response('{"Key":"me/$id/upload"}', 200);
            }
            if (path == '/rest/v1/chat_in') {
              inbox.add(jsonDecode(request.body) as Map<String, dynamic>);
            }
            return null;
          },
        );

        Future<void> paste() async {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        }

        final draft = Agents.instance.attachmentDraftOf(id);
        await tester.enterText(draftField, 'Caption');
        await tester.pump();
        await paste();
        expect(imageReads, 1);
        // The channel is mocked, while the staged copy uses real file I/O.
        for (var i = 0; i < 50 && draft.value.isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        expect(draft.value, hasLength(1));
        copy = attachments.fileOf(draft.value.single)!;
        expect(copy.readAsBytesSync(), png);
        final preview = find.widgetWithText(ChatAttachmentChip, name);
        expect(
          tester.widget<ChatAttachmentChip>(preview).image,
          isA<FileImage>(),
        );
        expect(draftOf(tester).text, 'Caption');
        expect(textReads, 0);
        expect(
          tester.widget<TextField>(draftField).focusNode!.hasFocus,
          isTrue,
        );
        expect(inbox, isEmpty);

        clipboard = null;
        await paste();
        await tester.pump();
        expect(draftOf(tester).text, 'Caption plus text');
        expect(textReads, 1);

        clipboard = {'mime': 'image/png', 'tooBig': true};
        await paste();
        await tester.pump();
        expect(find.text(S.forCode('en').chatFileTooBig(name)), findsOneWidget);
        expect(draft.value, hasLength(1));
        expect(textReads, 1);

        await sendDraft(tester);
        expect(draft.value, isEmpty);
        for (var i = 0; i < 250 && inbox.isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        expect(inbox.single['data'], 'Caption plus text');
        expect(
          (inbox.single['files'] as List).single,
          containsPair('name', name),
        );
        expect(
          (inbox.single['files'] as List).single,
          containsPair('mime', 'image/png'),
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    for (final reducedMotion in [false, true]) {
      testWidgets(
        'sending moves the draft into its bubble with reduced motion $reducedMotion',
        (tester) async {
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              FakeAccessibilityFeatures(disableAnimations: reducedMotion);
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
          await openBegun(tester, id: 'lift-message-$reducedMotion');
          tester.view.viewInsets = FakeViewPadding(
            bottom: 180 * tester.view.devicePixelRatio,
          );
          const words = 'Lift this draft';
          await tester.enterText(draftField, words);
          await tester.pump();
          final draft = tester.getTopLeft(draftField);
          await tester.tap(find.byTooltip(S.forCode('en').chatSendNow));
          await tester.pump();

          final message = saidInTalk(words);
          expect(message, findsOneWidget);
          expect(draftOf(tester).text, isEmpty);
          final start = tester.getTopLeft(message);
          await tester.pump(const Duration(milliseconds: 60));
          final midway = tester.getTopLeft(message);
          await tester.pump(const Duration(milliseconds: 150));
          final rest = tester.getTopLeft(message);
          if (reducedMotion) {
            expect(start, rest);
            expect(midway, rest);
          } else {
            expect(start.dx, closeTo(draft.dx + 16, 1));
            expect(start.dy, closeTo(draft.dy + 14, 1));
            expect(midway.dx, greaterThan(start.dx));
            expect(midway.dx, lessThan(rest.dx));
            expect(midway.dy, lessThan(start.dy));
            expect(midway.dy, greaterThan(rest.dy));
          }
          expect(rest.dy, lessThan(tester.getTopLeft(draftField).dy));
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    testWidgets(
      'wide Linux chat floats its composer and Enter sends',
      (tester) async {
        const ground = Color(0xFF1B2433);
        const messageBar = Color(0x80542871);
        final previousLook = Look.current;
        Look.current = Look.defaults
            .withColour(Surface.ground, Brightness.dark, ground)
            .withColour(Surface.messageBar, Brightness.dark, messageBar)
            .withEffects(Surface.messageBar, const []);
        addTearDown(() => Look.current = previousLook);
        final sent = <String>[];
        await openBegun(tester, id: 'linux-composer', sent: sent, wide: true);

        final talk = find.byType(TalkView);
        final view = find.descendant(
          of: talk,
          matching: find.byType(CustomScrollView),
        );
        final screen = tester.getRect(find.byType(ChatScreen));
        final fade = find.byWidgetPredicate(
          (w) => w is EdgeFade && w.surface == Surface.messageBar,
        );
        expect(
          tester.widget<TalkOverlap>(find.byType(TalkOverlap)).height,
          greaterThan(0),
        );
        expect(tester.getRect(view).bottom, closeTo(screen.bottom, 1));
        expect(tester.getRect(fade).bottom, screen.bottom);
        expect(
          tester.getRect(fade).top,
          lessThan(tester.getRect(draftField).top),
        );
        final paint = find.descendant(
          of: fade,
          matching: find.byType(DecoratedBox),
        );
        final decoration =
            tester.widget<DecoratedBox>(paint).decoration as BoxDecoration;
        final tint = Color.alphaBlend(messageBar, ground);
        expect((decoration.gradient! as LinearGradient).colors, [
          tint.withValues(alpha: 0),
          tint.withValues(alpha: 0.8),
        ]);
        expect(paint.hitTestable(), findsNothing);
        expect(find.byType(Island), findsNWidgets(3));
        expect(
          tester
              .widgetList<Island>(find.byType(Island))
              .every((i) => i.onGround),
          isTrue,
        );

        await tester.enterText(draftField, 'From Linux');
        await tester.runAsync(() async {
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        });
        await tester.pump();
        expect(sent, ['From Linux']);
        expect(draftOf(tester).text, isEmpty);
        expect(saidInTalk('From Linux'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets('formats a selected chat draft and sends its Markdown', (
      tester,
    ) async {
      final sent = <String>[];
      await openBegun(tester, id: 'formatted-draft', sent: sent);
      await tester.enterText(draftField, 'Please review this');
      await formatSelection(tester, 'review', S.forCode('en').chatBold);
      final controller = draftOf(tester);
      expect(controller.text, 'Please **review** this');
      expect(controller.selection.textInside(controller.text), 'review');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(controller.text, 'Please ***review*** this');

      await sendDraft(tester);
      expect(sent, ['Please ***review*** this']);
      expect(controller.text, isEmpty);
      final words = tester.widget<Text>(saidInTalk('Please review this'));
      final emphasis = textRuns(
        words.textSpan,
      ).singleWhere((run) => run.$1 == 'review').$2;
      expect(emphasis.fontWeight, FontWeight.w700);
      expect(emphasis.fontStyle, FontStyle.italic);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final (label, original, source) in [
      ('an interior backtick', 'a`b', '``a`b``'),
      ('backticks at the edges', '`a``', '``` `a`` ```'),
      ('backticks across lines', 'a`b\n``c', '``a`b``\n``` ``c ```'),
    ]) {
      testWidgets('renders code with $label after composing and sending', (
        tester,
      ) async {
        final sent = <String>[];
        await openBegun(tester, id: 'code-$label', sent: sent);
        await tester.enterText(draftField, original);
        await formatSelection(tester, original, S.forCode('en').chatCode);
        expect(draftOf(tester).text, source);
        await sendDraft(tester);
        expect(sent, [source]);
        final bubble = tester.widget<Text>(saidInTalk(original));
        expect([
          for (final (text, style) in textRuns(bubble.textSpan))
            if (style.fontFamily == MarkdownText.mono) text,
        ], original.split('\n'));
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    for (final (label, bold, selected, following, source, styled) in [
      (
        'a leading tilde',
        false,
        '~5 minutes',
        '\nStill here',
        '~~\\~5 minutes~~\nStill here',
        '~5 minutes',
      ),
      ('an asterisk on its own line', true, '*', '', r'**\***', '*'),
      (
        'tildes across lines',
        false,
        '~first\nlast~',
        '',
        '~~\\~first~~\n~~last\\~~~',
        '~first\nlast~',
      ),
      (
        'an escaped asterisk',
        true,
        r'already \*',
        '',
        r'**already \***',
        'already *',
      ),
      ('a trailing backslash', true, r'path\', '', r'**path\\**', r'path\'),
    ]) {
      testWidgets('formats $label without hiding it', (tester) async {
        final sent = <String>[];
        final s = S.forCode('en');
        final original = '$selected$following';
        await openBegun(tester, id: 'literal-delimiter', sent: sent);
        await tester.enterText(draftField, original);
        await formatSelection(
          tester,
          selected,
          bold ? s.chatBold : s.chatStrike,
        );
        await sendDraft(tester);

        final visible = '$styled$following';
        final bubble = tester.widget<Text>(saidInTalk(visible));
        final runs = textRuns(bubble.textSpan).toList();
        expect([
          for (final (words, style) in runs)
            if (bold
                ? style.fontWeight == FontWeight.w700
                : style.decoration == TextDecoration.lineThrough)
              words,
        ], styled.split('\n'));
        expect(sent, [source]);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('formatting toggles keep nested styles and literal escapes', (
      tester,
    ) async {
      final s = S.forCode('en');
      await openBegun(tester, id: 'formatting-toggles');
      await tester.enterText(draftField, '*one*');
      await formatSelection(tester, '*one*', s.chatBold);
      expect(draftOf(tester).text, '***one***');
      await formatSelection(tester, 'one', s.chatBold);
      expect(draftOf(tester).text, '*one*');
      await formatSelection(tester, '*one*', s.chatItalic);
      expect(draftOf(tester).text, 'one');

      await tester.enterText(draftField, '~5 minutes');
      await formatSelection(tester, '~5 minutes', s.chatStrike);
      final draft = draftOf(tester);
      expect(draft.selection.textInside(draft.text), r'\~5 minutes');
      await formatSelection(tester, r'\~5 minutes', s.chatStrike);
      expect(draft.text, r'\~5 minutes');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final outerBold in [true, false]) {
      final (outer, inner) = outerBold
          ? ('bold', 'italic')
          : ('italic', 'bold');
      testWidgets('renders $inner inside $outer after composing and sending', (
        tester,
      ) async {
        final sent = <String>[];
        final s = S.forCode('en');
        await openBegun(tester, id: 'nested-$outer', sent: sent);
        await tester.enterText(draftField, 'one two');
        await formatSelection(
          tester,
          'one two',
          outerBold ? s.chatBold : s.chatItalic,
        );
        await formatSelection(
          tester,
          'two',
          outerBold ? s.chatItalic : s.chatBold,
        );
        final source = outerBold ? '**one *two***' : '*one **two***';
        expect(draftOf(tester).text, source);
        await sendDraft(tester);
        expect(sent, [source]);
        final bubble = tester.widget<Text>(saidInTalk('one two'));
        final runs = textRuns(bubble.textSpan).toList();
        expect(runs.map((run) => run.$1), ['one ', 'two']);
        expect(runs.first.$2.fontWeight, outerBold ? FontWeight.w700 : null);
        expect(runs.first.$2.fontStyle, outerBold ? null : FontStyle.italic);
        expect(runs.last.$2.fontWeight, FontWeight.w700);
        expect(runs.last.$2.fontStyle, FontStyle.italic);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('uses the custom send colour with or without a draft', (
      tester,
    ) async {
      Finder button() => find.byWidgetPredicate(
        (w) => w is SurfaceBox && w.surface == Surface.sendButton,
      );
      Color? accentOf() => tester
          .widget<Material>(
            find.descendant(of: button(), matching: find.byType(Material)),
          )
          .color;

      // As built, the raised grey it always was.
      await openBegun(tester, id: 'send-button');
      expect(button(), findsOneWidget);
      final context = tester.element(button());
      expect(
        SurfaceBox.drawnOf(context, Surface.sendButton).colour,
        AppTheme.of(context).panelHi,
      );
      final field = find.byType(TextField).last;
      await tester.enterText(field, 'Go on');
      await tester.pump();
      expect(accentOf(), Theme.of(context).colorScheme.primary);
      await tester.pumpWidget(const SizedBox.shrink());

      // Its own colour and effects, set apart from the menus'.
      const colour = Color(0xFFFFFFC0);
      final noise = Effect(EffectKind.noise);
      Look.current = Look.defaults
          .withColour(Surface.sendButton, Brightness.dark, colour)
          .withEffects(Surface.sendButton, [noise]);
      addTearDown(() => Look.current = Look.defaults);
      await openBegun(tester, id: 'send-button');
      SurfaceDrawn drawn() =>
          SurfaceBox.drawnOf(tester.element(button()), Surface.sendButton);
      expect(drawn().colour, colour);
      expect(drawn().effects, [noise]);
      expect(
        SurfaceBox.drawnOf(tester.element(button()), Surface.menus).colour,
        isNot(colour),
      );
      expect(accentOf(), Colors.transparent);

      await tester.enterText(field, 'Go on');
      await tester.pump();
      expect(accentOf(), Colors.transparent);
      expect(drawn().colour, colour);
      expect(drawn().effects, [noise]);
      expect(
        IconTheme.of(
          tester.element(find.byIcon(Icons.arrow_upward_rounded)),
        ).color,
        const Color(0xFF111112),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets("shows a begun chat's first message until its worker says it", (
      tester,
    ) async {
      await openBegun(tester);
      expect(saidInTalk('Do it'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('shows no first message on its way for a chat that has said '
        'the user\'s words', (tester) async {
      await openBegun(
        tester,
        items: [
          {
            'id': 'u1',
            'seq': 0,
            'kind': 'user',
            'body': {'text': 'Something else'},
          },
        ],
      );
      expect(saidInTalk('Something else'), findsOneWidget);
      expect(saidInTalk('Do it'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the message popup leaves time and ticks on the bubble', (
      tester,
    ) async {
      final now = DateTime.now();
      final at = DateTime(now.year, now.month, now.day, 9, 17);
      await openBegun(
        tester,
        items: [
          {
            'id': 'u1',
            'seq': 0,
            'kind': 'user',
            'body': {'text': 'Original message'},
            'at': at.toIso8601String(),
          },
          {
            'id': 'm1',
            'seq': 1,
            'kind': 'text',
            'body': {'text': 'Got it'},
          },
        ],
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      final copied = <String>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(call.arguments['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      final message = saidInTalk('Original message');
      final stamp = Dates.time(
        at,
        h24: MediaQuery.alwaysUse24HourFormatOf(tester.element(message)),
      );
      await tester.tap(message);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final menu = find.byWidgetPredicate(
        (widget) => widget is SurfaceBox && widget.surface == Surface.menus,
      );
      for (final mark in [
        find.text(stamp),
        find.byIcon(Icons.done_all_rounded),
      ]) {
        expect(
          find.descendant(of: find.byType(TalkView), matching: mark),
          findsOneWidget,
        );
        expect(find.descendant(of: menu, matching: mark), findsNothing);
      }
      expect(
        find.descendant(of: menu, matching: find.byType(PopupMenuDivider)),
        findsNothing,
      );
      final copy = find.descendant(
        of: menu,
        matching: find.text(S.forCode('en').chatCopy),
      );
      await tester.tap(copy);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(copied, ['Original message']);
      expect(copy, findsNothing);

      ScaffoldMessenger.of(tester.element(message)).removeCurrentSnackBar();
      await tester.tap(message);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final s = S.forCode('en');
      await tester.tap(find.text(s.chatEdit));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text(s.chatEditing), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Original message',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a held chat has no start button in the list', (tester) async {
      final agents = Agents.instance;
      final now = DateTime.now().toIso8601String();
      final held = {
        'id': 'held',
        'title': 'Held chat',
        'agent': 'claude',
        'mode': 'chat',
        'state': 'waiting',
        'prompt': 'Held chat',
        'updated_at': now,
      };
      final ended = {...held, 'id': 'ended', 'title': 'Ended chat'}
        ..['state'] = 'ended';
      final worker = {
        'id': 'worker',
        'name': 'Desk',
        'seen_at': now,
        'agents': [
          {'id': 'claude', 'label': 'Claude'},
        ],
      };
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            final table = request.url.pathSegments.last;
            return http.Response(
              jsonEncode(switch (table) {
                'chats' => [held, ended],
                'workers' => [worker],
                _ => [],
              }),
              200,
              request: request,
            );
          }),
        ),
      ))!;
      agents
        ..clientForTest = client
        ..signedInForTest = true
        ..chats = [Chat.fromJson(held), Chat.fromJson(ended)];
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..signedInForTest = null
          ..workers = const []
          ..chats = const [];
        await client.dispose();
      });

      await pump(tester, 'en', const AgentsScreen());
      // Started from its own field, not from its card.
      expect(find.text('Held chat'), findsOneWidget);
      expect(find.byTooltip(S.forCode('en').chatStartNow), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('restores each chat draft after leaving the chat', (
      tester,
    ) async {
      final agents = Agents.instance;
      final previous = agents.chats;
      const ids = ['draft-chat-a', 'draft-chat-b'];
      agents.chats = [
        for (final id in ids)
          Chat(
            id: id,
            title: id,
            agent: 'shell',
            state: ChatState.idle,
            updatedAt: DateTime.now(),
          ),
      ];
      addTearDown(() {
        agents.chats = previous;
        for (final id in ids) {
          agents.draftOf(id).value = '';
        }
      });
      final field = find.byType(TextField);
      String input() => tester.widget<TextField>(field).controller!.text;

      Future<void> open(String id) async {
        await pump(tester, 'en', ChatScreen(chat: id));
        if (agents.draftOf(id).value.isEmpty) await showCommandField(tester);
      }

      Future<void> leave() async {
        await tester.pumpWidget(const SizedBox.shrink());
        expect(field, findsNothing);
      }

      await open(ids.first);
      // The stock message bar has no blur.
      expect(messageBarSurface, findsOneWidget);
      expect(messageBarFilters, findsNothing);
      await tester.enterText(field, 'first line\nsecond line  ');
      await leave();
      await open(ids.last);
      expect(input(), isEmpty);
      await tester.enterText(field, 'another chat');
      await leave();

      await open(ids.first);
      expect(input(), 'first line\nsecond line  ');
      await tester.enterText(field, '');
      await leave();
      await open(ids.first);
      expect(input(), isEmpty);
      await leave();
      await open(ids.last);
      expect(input(), 'another chat');
      await leave();
    });

    testWidgets(
      'the tablet message bar blurs the transcript with Midnight Glass',
      (tester) async {
        final previous = Look.current;
        addTearDown(() => Look.current = previous);
        Look.current = LookPreset.builtIn
            .singleWhere((preset) => preset.name == 'Midnight Glass')
            .look;
        await openBegun(tester, id: 'tablet-blur', items: selectionRows);
        // The tablet's chat column is capped at 640 logical pixels.
        tester.view.physicalSize = const Size(1920, 2880);
        await tester.pump();

        final field = tester.getRect(draftField);
        final scroll = find.descendant(
          of: find.byType(TalkView),
          matching: find.byType(CustomScrollView),
        );
        expect(tester.getRect(scroll).contains(field.center), isTrue);
        final filters = find.ancestor(
          of: draftField,
          matching: find.byType(BackdropFilter),
        );
        expect(filters, findsOneWidget);
        expect(tester.getRect(filters).contains(field.center), isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    group('shell keyboard', () {
      const id = 'shell-keys';
      final field = find.byType(TextField);
      final tab = find.text('tab');
      final enter = find.byIcon(Icons.keyboard_return_rounded);
      final erase = find.byIcon(Icons.backspace_outlined);
      final agents = Agents.instance;
      final sent = <(String, String)>[];

      Future<void> openShell(WidgetTester tester, {int status = 201}) async {
        sent.clear();
        final previous = agents.chats;
        agents.chats = [
          Chat(
            id: id,
            title: 'Shell',
            agent: 'shell',
            state: ChatState.running,
            updatedAt: DateTime.now(),
          ),
        ];
        await pump(tester, 'en', const ChatScreen(chat: id));
        final client = (await tester.runAsync(
          () async => SupabaseClient(
            'https://example.invalid',
            'anon',
            authOptions: const AuthClientOptions(autoRefreshToken: false),
            httpClient: MockClient((request) async {
              final row = jsonDecode(request.body) as Map<String, dynamic>;
              // Opening the menu can outlast the terminal resize timer.
              // Only refuse the input under test.
              if (row['kind'] == 'size') {
                return http.Response('', 201, request: request);
              }
              sent.add((row['kind'] as String, row['data'] as String));
              return http.Response('', status, request: request);
            }),
          ),
        ))!;
        agents.clientForTest = client;
        addTearDown(() async {
          agents.clientForTest = null;
          agents.chats = previous;
          agents.draftOf(id).value = '';
          await client.dispose();
        });
      }

      Future<TextEditingController> open(
        WidgetTester tester, {
        int status = 201,
      }) async {
        await openShell(tester, status: status);
        await showCommandField(tester);
        return tester.widget<TextField>(field).controller!;
      }

      final view = find.byType(TerminalView);

      testWidgets(
        'shell shortcuts leave room for fingers and keep navigation fixed',
        (tester) async {
          await openShell(tester);
          final keys = find.byType(TerminalKeys);
          final taps = find.descendant(
            of: keys,
            matching: find.byType(InkWell),
          );
          final caps = find.descendant(
            of: keys,
            matching: find.byWidgetPredicate(
              (w) => w is SurfaceBox && w.surface == Surface.actionBars,
            ),
          );
          void checkKeys(int count, double minWidth) {
            expect(taps, findsNWidgets(count));
            expect(caps, findsNWidgets(count));
            for (var i = 0; i < count; i++) {
              final tap = tester.getRect(taps.at(i));
              final cap = tester.getRect(caps.at(i));
              expect(tap.width, greaterThanOrEqualTo(minWidth));
              expect(tap.height, 48);
              expect(cap.height, 38);
              expect(cap.width, closeTo(tap.width - 8, 0.01));
              expect(cap.center, tap.center);
            }
          }

          final more = find.byIcon(Icons.code_rounded);
          final back = find.byIcon(Icons.keyboard_alt_outlined);
          final left = find.byIcon(Icons.keyboard_arrow_left_rounded);
          final right = find.byIcon(Icons.keyboard_arrow_right_rounded);
          final up = find.byIcon(Icons.keyboard_arrow_up_rounded);
          final down = find.byIcon(Icons.keyboard_arrow_down_rounded);
          final fixed = [tab, up, left, down, right, enter];
          final terminal = tester.widget<TerminalView>(view).terminal;
          for (final width in [320, 360, 390, 720]) {
            tester.view.physicalSize = Size(width * 3.0, 1920);
            await tester.pump();
            checkKeys(12, 48);
            final rows = terminal.viewHeight;
            final positions = fixed.map(tester.getCenter).toList();
            final centre = tester.getCenter(down);
            expect(tester.getCenter(up).dx, closeTo(centre.dx, 0.01));
            expect(tester.getCenter(up).dy, centre.dy - 48);
            expect(tester.getCenter(left).dy, centre.dy);
            expect(tester.getCenter(right).dy, centre.dy);
            expect(tester.getCenter(left).dx, lessThan(centre.dx));
            expect(tester.getCenter(right).dx, greaterThan(centre.dx));
            final toggle = tester.getCenter(more);
            await tester.tap(more);
            await tester.pump();
            expect(terminal.viewHeight, rows);
            expect(fixed.map(tester.getCenter), positions);
            expect(tester.getCenter(back), toggle);
            checkKeys(13, 44);
            await tester.tap(back);
            await tester.pump();
          }
          expect(sent, isEmpty);
          expect(tester.testTextInput.isVisible, isTrue);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );

      testWidgets('symbols, Tab and cursor keys work together at the prompt', (
        tester,
      ) async {
        await openShell(tester);
        const symbols = ['_', '~', '|', '&', r'$'];
        for (final key in [
          find.text('.'),
          find.byIcon(Icons.code_rounded),
          for (final symbol in symbols) find.text(symbol),
          find.text('⇧tab'),
          tab,
          find.byIcon(Icons.keyboard_arrow_up_rounded),
          find.byIcon(Icons.keyboard_arrow_left_rounded),
          find.byIcon(Icons.keyboard_arrow_down_rounded),
          find.byIcon(Icons.keyboard_arrow_right_rounded),
          find.byIcon(Icons.keyboard_alt_outlined),
          find.text('Ctrl+C'),
          find.text('esc'),
        ]) {
          await tester.tap(key);
          await tester.pump();
        }
        expect(sent, [
          ('keys', '.'),
          for (final symbol in symbols) ('keys', symbol),
          ('keys', '\x1b[Z'),
          ('keys', '\t'),
          ('keys', '\x1b[A'),
          ('keys', '\x1b[D'),
          ('keys', '\x1b[B'),
          ('keys', '\x1b[C'),
          ('keys', '\x03'),
          ('keys', '\x1b'),
        ]);
        expect(tester.testTextInput.isVisible, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets(
        'Backspace edits the prompt and the menu opens a local draft',
        (tester) async {
          await openShell(tester);
          expect(find.byIcon(Icons.edit_outlined), findsNothing);
          expect(tester.getCenter(erase).dy, tester.getCenter(enter).dy - 48);
          await tester.tap(erase);
          await tester.pump();
          expect(sent, [('keys', '\x7f')]);

          await tester.tap(find.byIcon(Icons.code_rounded));
          await tester.pump();
          await showCommandField(tester);
          expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
          expect(find.byTooltip('Terminal'), findsOneWidget);
          expect(sent, [('keys', '\x7f')]);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant({
          TargetPlatform.android,
          TargetPlatform.linux,
        }),
      );

      testWidgets('types at the prompt without submitting a line', (
        tester,
      ) async {
        await openShell(tester);
        expect(field, findsNothing);
        final ime = tester.testTextInput;
        expect(ime.isVisible, isTrue);
        // xterm leaves two spaces so IMEs can report Backspace.
        ime.enterText('  c');
        await tester.pump();
        expect(sent, [('keys', 'c')]);
        ime.enterText('  d ');
        await tester.pump();
        await tester.tap(find.text('/'));
        await tester.pump();
        await tester.tap(tab);
        await tester.pump();
        ime.enterText(' ');
        await tester.pump();
        await ime.receiveAction(TextInputAction.done);
        await tester.pump();
        expect(sent.skip(1), [
          ('keys', 'd '),
          ('keys', '/'),
          ('keys', '\t'),
          ('keys', '\x7f'),
          ('keys', '\r'),
        ]);
        expect(agents.draftOf(id).value, isEmpty);
        expect(ime.isVisible, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('sends only committed text and disconnects on exit', (
        tester,
      ) async {
        await openShell(tester);
        final ime = tester.testTextInput;
        ime.updateEditingValue(
          const TextEditingValue(
            text: '  e',
            composing: TextRange(start: 2, end: 3),
          ),
        );
        await tester.pump();
        expect(sent, isEmpty);
        ime.enterText('  é');
        await tester.pump();
        expect(sent, [('keys', 'é')]);

        agents
          ..clientForTest = null
          ..chats = [
            Chat(
              id: id,
              agent: 'shell',
              state: ChatState.ended,
              updatedAt: DateTime.now(),
            ),
          ];
        await agents.load();
        await tester.pump();
        await tester.pump();
        expect(tester.widget<TerminalView>(view).readOnly, isTrue);
        expect(ime.hasAnyClients, isFalse);
        expect(tab, findsNothing);
        final s = S.forCode('en');
        await tester.tap(find.byTooltip(s.chatMore));
        await tester.pumpAndSettle();
        expect(find.text(s.shellCommandEditor), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('switching back never hands off a hidden draft', (
        tester,
      ) async {
        final input = await open(tester);
        await tester.enterText(field, 'keep this');
        await tester.tap(find.byTooltip('Terminal'));
        await tester.pump();
        expect(field, findsNothing);
        expect(
          tester.state<TerminalViewState>(view).hasInputConnection,
          isTrue,
        );
        tester.testTextInput.enterText('  x');
        await tester.pump();
        await tester.tap(tab);
        await tester.pump();
        await tester.tap(enter);
        await tester.pump();
        expect(sent, [('keys', 'x'), ('keys', '\t'), ('keys', '\r')]);
        await showCommandField(tester);
        expect(input.text, 'keep this');
        expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('direct paste cannot submit a command', (tester) async {
        await openShell(tester);
        await tester.tap(view);
        await tester.pump(kDoubleTapTimeout);
        tester.testTextInput.enterText('  one\ntwo');
        tester.testTextInput.enterText('  \n');
        await tester.pump();
        final terminal = tester.widget<TerminalView>(view).terminal;
        terminal.paste('one\r');
        await tester.pump();
        expect(sent, isEmpty);
        expect(find.text(S.forCode('en').shellPlainLine), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets(
        'the Linux shell accepts keys immediately',
        (tester) async {
          await openShell(tester);
          expect(field, findsNothing);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(sent, [('keys', 'a'), ('keys', '\x1b[D'), ('keys', '\r')]);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant.only(TargetPlatform.linux),
      );

      testWidgets(
        'Tab hands off the prefix once and Enter accepts the completion',
        (tester) async {
          final input = await open(tester);
          final editor = tester.widget<TextField>(field);
          expect(editor.autocorrect, isFalse);
          expect(editor.enableSuggestions, isFalse);
          expect(editor.textInputAction, TextInputAction.send);
          await tester.enterText(field, 'cd Doc');
          await tester.tap(tab);
          await tester.pump();
          expect(sent, [('keys', 'cd Doc\t')]);
          expect(input.text, isEmpty);
          expect(agents.draftOf(id).value, isEmpty);
          expect(editor.focusNode!.hasFocus, isTrue);
          await tester.tap(tab);
          await tester.pump();
          expect(sent.last, ('keys', '\t'));
          await tester.tap(enter);
          await tester.pump();
          expect(sent, [('keys', 'cd Doc\t'), ('keys', '\t'), ('keys', '\r')]);
          await tester.enterText(field, 'ls ');
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(sent.last, ('keys', 'ls \t'));
          await tester.testTextInput.receiveAction(TextInputAction.send);
          await tester.pump();
          expect(sent.last, ('keys', '\r'));
          expect(editor.focusNode!.hasFocus, isTrue);
          await tester.enterText(field, 'pwd');
          await tester.tap(enter);
          await tester.pump();
          expect(sent.last, ('line', 'pwd'));
          expect(sent, hasLength(6));
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(sent.skip(6), [
            ('keys', '\x1b[A'),
            ('keys', '\x7f'),
            ('keys', '\r'),
          ]);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );

      testWidgets(
        'edits symbols locally and navigates the prompt after handoff',
        (tester) async {
          final input = await open(tester);
          await tester.enterText(field, 'cd ~?src');
          input.selection = const TextSelection(baseOffset: 4, extentOffset: 5);
          await tester.tap(find.text('/'));
          expect(input.text, 'cd ~/src');
          expect(input.selection.extentOffset, 5);
          await tester.tap(find.text('.'));
          expect(input.text, 'cd ~/.src');
          await tester.tap(erase);
          expect(input.text, 'cd ~/src');
          expect(sent, isEmpty);
          await tester.enterText(field, 'echo 👩‍💻');
          await tester.tap(erase);
          expect(input.text, 'echo ');
          await tester.tap(find.byIcon(Icons.keyboard_arrow_left_rounded));
          await tester.pump();
          expect(input.text, isEmpty);
          await tester.tap(erase);
          await tester.pump();
          expect(sent, [('keys', 'echo \x1b[D'), ('keys', '\x7f')]);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );

      testWidgets('keeps pasted control characters local on Tab', (
        tester,
      ) async {
        final input = await open(tester);
        for (final text in ['one\ntwo', 'one\rtwo', 'one\x1btwo']) {
          await tester.enterText(field, text);
          await tester.tap(tab);
          await tester.pump();
          expect(input.text, text);
          expect(sent, isEmpty);
        }
        expect(find.text(S.forCode('en').shellPlainLine), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      });

      testWidgets('puts a refused prefix back in the field', (tester) async {
        final input = await open(tester, status: 400);
        await tester.enterText(field, 'cd Doc');
        await tester.tap(tab);
        await tester.pump();
        expect(sent, [('keys', 'cd Doc\t')]);
        expect(input.text, 'cd Doc');
        await tester.pumpWidget(const SizedBox.shrink());
      });
    });

    testWidgets('terminal output scrolls under the floating chat controls', (
      tester,
    ) async {
      const insets = FakeViewPadding(top: 90, bottom: 72);
      tester.view.viewPadding = insets;
      tester.view.padding = insets;
      final agents = Agents.instance;
      final previous = agents.chats;
      final previousLook = Look.current;
      addTearDown(() {
        agents.chats = previous;
        Look.current = previousLook;
      });
      Look.current = LookPreset.builtIn
          .singleWhere((preset) => preset.name == 'Midnight Glass')
          .look;
      agents.chats = [
        Chat(
          id: 'shell-scroll',
          title: 'Shell',
          agent: 'shell',
          state: ChatState.idle,
          updatedAt: DateTime.now(),
        ),
      ];
      await pump(tester, 'en', const ChatScreen(chat: 'shell-scroll'));

      expect(messageBarSurface, findsNothing);
      final screen = tester.getRect(find.byType(ChatScreen));
      final view = find.byType(TerminalView);
      expect(tester.getRect(view), screen);
      final header = tester.getRect(
        find.byWidgetPredicate((w) => w is EdgeFade && w.atTop),
      );
      final footer = find.byWidgetPredicate((w) => w is EdgeFade && !w.atTop);
      final keys = find.byWidgetPredicate(
        (w) => w is SurfaceBox && w.surface == Surface.actionBars,
      );
      expect(header.top, screen.top);
      expect(
        header.bottom,
        greaterThan(tester.getBottomLeft(find.text('Shell')).dy),
      );
      expect(
        tester.getRect(footer).contains(tester.getCenter(keys.first)),
        isTrue,
      );
      expect(tester.getRect(footer).bottom, screen.bottom);
      final state = tester.state<TerminalViewState>(view);
      final terminal = state.widget.terminal;
      final scroll = state.widget.scrollController!;
      final render = state.renderTerminal;
      double promptBottom() =>
          render.localToGlobal(state.cursorRect.bottomLeft).dy;
      expect(
        render.localToGlobal(state.cursorRect.topLeft).dy,
        greaterThan(header.bottom),
      );
      terminal.write(List.filled(100, 'output\r\n').join());
      await tester.pump();
      expect(promptBottom(), lessThan(tester.getTopLeft(keys.first).dy));
      final rows = terminal.viewHeight;
      final bottom = promptBottom();
      scroll.jumpTo(scroll.position.maxScrollExtent - 100);
      await tester.pump();
      expect(promptBottom(), greaterThan(tester.getTopLeft(keys.first).dy));
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();

      tester.view.viewInsets = const FakeViewPadding(bottom: 600);
      tester.view.padding = const FakeViewPadding(top: 90);
      await tester.pump();
      expect(terminal.viewHeight, lessThan(rows));
      expect(promptBottom(), closeTo(bottom - 176, 1));
      expect(promptBottom(), lessThan(tester.getTopLeft(keys.first).dy));
      await showCommandField(tester);
      expect(promptBottom(), lessThan(tester.getTopLeft(keys.first).dy));
      expect(messageBarFilters, findsOneWidget);
      final filters = tester.widgetList<BackdropFilter>(
        find.descendant(of: keys, matching: find.byType(BackdropFilter)),
      );
      expect(filters, hasLength(12));
      final copy = tester
          .widget<BackdropFilter>(messageBarFilters)
          .backdropGroupKey;
      expect(copy, isNotNull);
      expect(
        filters.every((filter) => filter.backdropGroupKey == copy),
        isTrue,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the terminal message bar respects solid and legacy fills', (
      tester,
    ) async {
      final agents = Agents.instance;
      final previous = agents.chats;
      const id = 'solid-composer';
      agents.chats = [
        Chat(
          id: id,
          title: id,
          agent: 'shell',
          state: ChatState.idle,
          updatedAt: DateTime.now(),
        ),
      ];
      addTearDown(() {
        agents.chats = previous;
        Look.current = Look.defaults;
      });
      const fieldColour = Color(0xFF556015);
      const messageColour = Color(0xFF25405C);
      final fields = Look.defaults
          .withColour(Surface.field, Brightness.dark, fieldColour)
          .withEffects(Surface.field, const []);
      Look.current = fields;
      await pump(tester, 'en', const ChatScreen(chat: id));
      await showCommandField(tester);
      expect(messageBarFilters, findsNothing);
      SurfaceDrawn drawn() => SurfaceBox.drawnOf(
        tester.element(messageBarSurface),
        Surface.messageBar,
        frostOnGround: tester
            .widget<SurfaceBox>(messageBarSurface)
            .frostOnGround,
      );
      expect(drawn().glass, isFalse);
      expect(drawn().effects, Surface.messageBar.stock);
      expect(drawn().colour, isNot(fieldColour));
      await tester.pumpWidget(const SizedBox.shrink());

      final picked = fields
          .withColour(Surface.messageBar, Brightness.dark, messageColour)
          .withEffects(Surface.messageBar, const []);
      Look.current = Look.fromStorage(picked.toStorage());
      await pump(tester, 'en', const ChatScreen(chat: id));
      await showCommandField(tester);
      expect(drawn().colour, messageColour);
      expect(drawn().effects, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());

      // Kept before a glass was one by its blur: Solid picked, or the
      // fields' grain alone, kept the chat's field solid, and still does.
      for (final kept in [
        '{"v":4,"glass":{"field":false}}',
        '{"v":4,"effects":{"field":[{"kind":"grain"}]}}',
      ]) {
        Look.current = Look.fromStorage(kept);
        await pump(tester, 'en', const ChatScreen(chat: id));
        await showCommandField(tester);
        expect(messageBarFilters, findsNothing, reason: kept);
        expect(drawn().effects, isEmpty, reason: kept);
        await tester.pumpWidget(const SizedBox.shrink());
      }

      // A blur inherited from Fields now samples the terminal like chat.
      Look.current = Look.fromStorage(
        '{"v":4,"pipelines":[{"id":1,"name":"Frost","effects":'
        '[{"kind":"blur","radius":12}]}],"uses":{"field":1}}',
      );
      await pump(tester, 'en', const ChatScreen(chat: id));
      await showCommandField(tester);
      expect(drawn().glass, isTrue);
      expect(messageBarFilters, findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final reduced in [false, true]) {
      testWidgets(
        'Back while opening the editor with reduced motion $reduced',
        (tester) async {
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              FakeAccessibilityFeatures(disableAnimations: reduced);
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
          await openBegun(tester, id: 'editor-back-$reduced', state: 'idle');
          final s = S.forCode('en');
          const draft = 'One\nTwo\nThree';
          await tester.enterText(draftField, draft);
          await tester.pump();
          final compact = tester.getRect(draftField);
          await tester.tap(find.byTooltip(s.chatExpandComposer));
          await tester.pump();
          final start = tester.getRect(draftField);
          await tester.pump(const Duration(milliseconds: 60));
          final beforeBack = tester.getRect(draftField);
          if (reduced) {
            expect(start, beforeBack);
            expect(start.height, greaterThan(compact.height));
          } else {
            expect(beforeBack.height, greaterThan(start.height));
          }
          await tester.binding.handlePopRoute();
          await tester.pump();
          if (reduced) {
            expect(tester.getRect(draftField), compact);
          } else {
            expect(tester.getRect(draftField), beforeBack);
            await tester.pump(const Duration(milliseconds: 40));
            expect(
              tester.getSize(draftField).height,
              inExclusiveRange(compact.height, beforeBack.height),
            );
          }
          await tester.pumpAndSettle();
          expect(tester.getRect(draftField), compact);
          expect(draftOf(tester).text, draft);
          expect(
            tester.widget<TextField>(draftField).focusNode!.hasFocus,
            isTrue,
          );
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    testWidgets('shrinking the editor keeps the transcript and Send in place', (
      tester,
    ) async {
      const id = 'editor-motion';
      await openBegun(tester, id: id, state: 'idle', acceptsFiles: true);
      addTearDown(() => Agents.instance.draftOf(id).value = '');
      tester.view.viewInsets = FakeViewPadding(
        bottom: 240 * tester.view.devicePixelRatio,
      );
      await tester.enterText(draftField, 'One\nTwo\nThree\nFour');
      await tester.pumpAndSettle();
      final s = S.forCode('en');
      final send = find.byTooltip(s.chatSendNow);
      final attach = find.byTooltip(s.chatAttachFiles);
      final talk = find.byType(TalkView, skipOffstage: false);
      final transcript = tester.widget<TalkView>(talk);
      final compact = tester.getRect(draftField);
      final button = tester.getCenter(send);
      final paperclip = tester.getCenter(attach);
      await tester.tap(find.byTooltip(s.chatExpandComposer));
      await tester.pumpAndSettle();
      final full = tester.getRect(draftField);
      await tester.tap(find.byTooltip(s.chatCollapseComposer));
      await tester.pump();

      // A late first frame should still show the start of the motion.
      await tester.pump(const Duration(milliseconds: 40));
      final first = tester.getRect(draftField);
      expect(
        first.top,
        inExclusiveRange(full.top, (full.top + compact.top) / 2),
      );
      await tester.pump(const Duration(milliseconds: 100));
      final last = tester.getRect(draftField);
      expect(last.top, inExclusiveRange(first.top, compact.top));
      expect((tester.getCenter(send) - button).distance, lessThan(3));
      expect((tester.getCenter(attach) - paperclip).distance, lessThan(3));
      await tester.pumpAndSettle();
      expect(tester.getRect(draftField), compact);
      expect(tester.widget<TalkView>(talk), same(transcript));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('expands the message editor and keeps the same draft', (
      tester,
    ) async {
      final agents = Agents.instance;
      const id = 'expanded-composer';
      const title = 'Composer test chat';
      final previous = agents.chats;
      final row = {
        'id': id,
        'title': title,
        'agent': 'codex',
        'mode': 'chat',
        'state': 'idle',
        'updated_at': DateTime.now().toIso8601String(),
      };
      final sent = <Map<String, dynamic>>[];
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            final table = request.url.pathSegments.last;
            if (table == 'chat_in' && request.method == 'POST') {
              sent.add(jsonDecode(request.body) as Map<String, dynamic>);
            }
            return http.Response(
              jsonEncode(table == 'chats' ? [row] : []),
              200,
              request: request,
            );
          }),
        ),
      ))!;
      agents
        ..clientForTest = client
        ..chats = [Chat.fromJson(row)];
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..chats = previous;
        agents.draftOf(id).value = '';
        tester.view.resetViewInsets();
        await client.dispose();
      });

      await pump(tester, 'en', const ChatScreen(chat: id));
      final s = S.forCode('en');
      final field = find.byType(TextField);
      final expand = find.byTooltip(s.chatExpandComposer);
      final collapse = find.byTooltip(s.chatCollapseComposer);
      final send = find.byTooltip(s.chatSendNow);
      TextField input() => tester.widget<TextField>(field);

      expect(expand, findsNothing);
      await tester.enterText(field, List.filled(18, 'wrapped').join(' '));
      await tester.pump();
      expect(expand, findsOneWidget);
      await tester.enterText(field, 'First line\nSecond line');
      await tester.pump();
      expect(expand, findsNothing);
      await tester.enterText(field, 'First line\nSecond line\n');
      await tester.pump();
      expect(expand, findsOneWidget);

      const initialDraft = 'First line\nSecond line\nThird line';
      const editedDraft = '$initialDraft\nFourth line';
      await tester.enterText(field, initialDraft);
      await tester.pump(const Duration(milliseconds: 600));
      expect(expand, findsOneWidget);
      expect(tester.getCenter(expand).dx, tester.getCenter(send).dx);
      expect(
        tester.getBottomLeft(expand).dy,
        lessThanOrEqualTo(tester.getTopLeft(send).dy),
      );
      final controller = input().controller!;
      controller.selection = const TextSelection.collapsed(offset: 5);
      final compactHeight = tester.getSize(field).height;
      await tester.tap(expand);
      await tester.pump();
      final opening = tester.getRect(field);
      expect(opening.height, closeTo(compactHeight, 10));
      await tester.pump(const Duration(milliseconds: 60));
      final midway = tester.getRect(field);
      expect(find.text(title), findsOneWidget);
      await tester.pumpAndSettle();
      final full = tester.getRect(field);
      expect(midway.left, inExclusiveRange(full.left, opening.left));
      expect(midway.top, inExclusiveRange(full.top, opening.top));
      expect(midway.height, inExclusiveRange(opening.height, full.height));

      expect(find.text(title), findsNothing);
      expect(input().expands, isTrue);
      expect(input().focusNode!.hasFocus, isTrue);
      expect(input().controller, same(controller));
      expect(controller.selection.baseOffset, 5);
      expect(tester.getSize(field).height, greaterThan(compactHeight));

      final sendBottom = tester.getBottomLeft(send).dy;
      tester.view.viewInsets = FakeViewPadding(
        bottom: 240 * tester.view.devicePixelRatio,
      );
      await tester.pump();
      expect(tester.getBottomLeft(send).dy, closeTo(sendBottom - 240, 1));

      await tester.enterText(field, editedDraft);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.byTooltip(s.chatUndo));
      await tester.pump();
      expect(controller.text, initialDraft);
      await tester.tap(find.byTooltip(s.chatRedo));
      await tester.pump();
      expect(controller.text, editedDraft);

      final openHeight = tester.getSize(field).height;
      await tester.tap(collapse);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final closingHeight = tester.getSize(field).height;
      expect(
        tester.getBottomLeft(field).dy,
        lessThanOrEqualTo(sendBottom - 240),
      );
      await tester.pumpAndSettle();
      expect(
        closingHeight,
        inExclusiveRange(tester.getSize(field).height, openHeight),
      );
      expect(find.text(title), findsOneWidget);
      expect(input().expands, isFalse);
      expect(input().focusNode!.hasFocus, isTrue);
      expect(controller.text, editedDraft);

      await tester.tap(expand);
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(input().expands, isFalse);
      expect(controller.text, editedDraft);

      await tester.tap(expand);
      await tester.pumpAndSettle();
      final origin = tester.getTopLeft(field);
      await tester.tap(send);
      await tester.pump();
      final bubble = find.descendant(
        of: find.byType(TalkView),
        matching: find.byWidgetPredicate(
          (w) => w is SurfaceBox && w.surface == Surface.bubble,
        ),
      );
      final start = tester.getTopLeft(bubble);
      expect(start.dx, closeTo(origin.dx + 2, 1));
      expect(start.dy, closeTo(origin.dy + 5, 1));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(bubble).dy, greaterThan(start.dy));
      expect(input().expands, isFalse);
      expect(controller.text, isEmpty);
      expect(sent.single['data'], editedDraft);
      expect(expand, findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('searches Codex models by ID and allows a custom model', (
      tester,
    ) async {
      Agents.instance.workers = [
        AgentWorker(
          id: 'worker',
          name: 'Worker',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: [
            AgentKind.fromJson({
              'id': 'codex',
              'label': 'Codex',
              'models': ['codex-fast', 'codex-deep'],
              'default_model': 'codex-fast',
              'model_labels': {
                'codex-fast': 'Fast model',
                'codex-deep': 'Deep model',
              },
            }),
          ],
        ),
      ];
      final s = S.forCode('en');
      await pump(tester, 'en', const NewChatScreen());
      final defaultTile = find.widgetWithText(ListTile, 'Fast model');
      expect(find.text('Fast model'), findsOneWidget);
      await tester.tap(find.text(s.chatModel));
      await tester.pumpAndSettle();
      final defaultChoice = tester.widget<ListTile>(defaultTile.last);
      expect(defaultChoice.selected, isTrue);
      expect((defaultChoice.subtitle as Text).data, s.chatDefault);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is ListTile &&
              widget.title is Text &&
              (widget.title as Text).data == s.chatDefault,
        ),
        findsNothing,
      );
      await tester.enterText(
        find.widgetWithText(TextField, s.search),
        'codex-deep',
      );
      await tester.pumpAndSettle();
      expect(
        tester.widgetList<ListTile>(defaultTile).any((tile) => tile.selected),
        isFalse,
      );
      await tester.tap(find.text('Deep model'));
      await tester.pumpAndSettle();

      expect(find.text('Deep model'), findsOneWidget);
      await tester.tap(find.text(s.chatModel));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.chatOther));
      await tester.pumpAndSettle();
      final dialog = find.byType(Dialog);
      await tester.enterText(
        find.descendant(of: dialog, matching: find.byType(TextField)),
        'custom-model',
      );
      await tester.tap(
        find.descendant(of: dialog, matching: find.text(s.save)),
      );
      await tester.pumpAndSettle();
      expect(find.text('custom-model'), findsOneWidget);
    });

    testWidgets('a written-in model is typed on the fields as set', (
      tester,
    ) async {
      Agents.instance.workers = [
        AgentWorker(
          id: 'worker',
          name: 'Worker',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: [
            AgentKind.fromJson({
              'id': 'codex',
              'label': 'Codex',
              'models': ['codex-fast'],
              'default_model': 'codex-fast',
            }),
          ],
        ),
      ];
      const red = Color(0xFFB03030);
      Look.current = Look.defaults.withColour(
        Surface.field,
        Brightness.dark,
        red,
      );
      addTearDown(() => Look.current = Look.defaults);
      final s = S.forCode('en');
      await pump(tester, 'en', const NewChatScreen());
      await tester.tap(find.text(s.chatModel));
      await tester.pumpAndSettle();
      // The search over the models is one of the fields.
      expect(
        find.ancestor(
          of: find.widgetWithText(TextField, s.search),
          matching: find.byType(FieldSurface),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text(s.chatOther));
      await tester.pumpAndSettle();
      final field = find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(FieldSurface),
      );
      expect(field, findsOneWidget);
      final fills = tester
          .widgetList<DecoratedBox>(
            find.descendant(of: field, matching: find.byType(DecoratedBox)),
          )
          .map((box) => (box.decoration as BoxDecoration?)?.color);
      expect(fills, contains(red));
    });

    testWidgets('a blurred field leaves its floating label whole', (
      tester,
    ) async {
      // The outlined field's label sits on its top edge, half above it:
      // a glass laid round the field clipped it in two. A field's blur is
      // a frost now, reading nothing of the screen.
      Look.current = Look.defaults.withEffects(Surface.field, [
        Effect(EffectKind.blur, const {'radius': 12.0}),
      ]);
      addTearDown(() => Look.current = Look.defaults);
      final s = S.forCode('en');
      final provider = TaskProvider();
      addTearDown(provider.dispose);
      await pump(
        tester,
        'en',
        ChangeNotifierProvider.value(
          value: provider,
          child: const NewChatScreen(
            tasks: [Task(id: 1, listId: 1, title: 'Review', createdAt: 0)],
          ),
        ),
      );
      final instructions = find.widgetWithText(TextField, s.chatForEach);
      expect(instructions, findsOneWidget);
      expect(
        find.ancestor(of: instructions, matching: find.byType(BackdropFilter)),
        findsNothing,
      );
      expect(
        find.ancestor(of: instructions, matching: find.byType(ClipRRect)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.ancestor(
            of: instructions,
            matching: find.byType(FieldSurface),
          ),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );
    });

    for (final hasDraft in [false, true]) {
      testWidgets(
        hasDraft
            ? 'Create preserves a recording and its draft alongside a role opening'
            : 'the first send names a new chat before the server accepts it',
        (tester) async {
          final agents = Agents.instance;
          final now = DateTime.now().toUtc().toIso8601String();
          final worker = {
            'id': 'w',
            'name': 'Desk',
            'seen_at': now,
            'agents': [
              {
                'id': 'claude',
                'label': 'Claude',
                'held': true,
                'talks': true,
                'rules': true,
                'files': true,
              },
              {
                'id': 'shell',
                'label': 'Shell',
                'prompt': 'type',
                'held': true,
                'files': true,
              },
              {'id': 'legacy', 'label': 'Legacy'},
              {
                'id': 'viewer',
                'label': 'Viewer',
                'prompt': 'none',
                'files': true,
              },
            ],
          };
          const opening = 'Follow the review checklist.';
          if (hasDraft) {
            SharedPreferences.setMockInitialValues({
              'agents_last': jsonEncode({
                'worker': 'w',
                'agent': 'shell',
                'roles': ['review'],
              }),
            });
          }
          final rows = <Map<String, dynamic>>[];
          final messages = <Map<String, dynamic>>[];
          final acceptMessage = Completer<void>();
          final client = (await tester.runAsync(
            () async => SupabaseClient(
              'https://example.invalid',
              'anon',
              authOptions: const AuthClientOptions(autoRefreshToken: false),
              realtimeClientOptions: RealtimeClientOptions(
                transport: (_, _) => throw StateError('Realtime unavailable'),
                disconnectOnEmptyChannelsAfter: Duration.zero,
              ),
              httpClient: MockClient((request) async {
                http.Response reply(Object data, [int status = 200]) =>
                    http.Response(jsonEncode(data), status, request: request);
                switch (request.url.pathSegments.last) {
                  case 'workers':
                    return reply([worker]);
                  case 'chats':
                    if (request.method == 'POST') {
                      final row =
                          jsonDecode(request.body) as Map<String, dynamic>;
                      rows.add({...row, 'updated_at': now});
                      return reply(rows.last, 201);
                    }
                    return reply(rows);
                  case 'chat_in' when request.method == 'POST':
                    messages.add(
                      jsonDecode(request.body) as Map<String, dynamic>,
                    );
                    await acceptMessage.future;
                    return reply({}, 201);
                  case 'agent_rules':
                    return reply([
                      {'id': 'check', 'name': 'Checklist', 'opening': opening},
                    ]);
                  case 'agent_roles':
                    return reply([
                      {
                        'id': 'review',
                        'name': 'Review',
                        'rules': ['check'],
                      },
                    ]);
                  default:
                    return reply([]);
                }
              }),
            ),
          ))!;
          agents
            ..clientForTest = client
            ..workers = [AgentWorker.fromJson(worker)]
            ..chats = const [];
          addTearDown(() async {
            agents
              ..clientForTest = null
              ..chats = const [];
            await client.dispose();
          });
          const file = Attachment(
            file: 'recording/video.mp4',
            name: 'video.mp4',
            mime: 'video/mp4',
          );
          File? copy;
          if (hasDraft) {
            final directory = Directory.systemTemp.createTempSync(
              'caldo-recording-setup',
            );
            final attachments = Attachments.instance;
            final previousDir = attachments.dir;
            attachments.dir = directory.path;
            final savedFile = attachments.fileOf(file)!
              ..createSync(recursive: true)
              ..writeAsStringSync('Recording contents');
            copy = savedFile;
            addTearDown(() {
              attachments.dir = previousDir;
              if (savedFile.existsSync()) savedFile.deleteSync();
              if (savedFile.parent.existsSync()) savedFile.parent.deleteSync();
              directory.deleteSync();
            });
          }
          final draft = hasDraft ? 'Review this recording.' : '';
          final s = S.forCode('en');
          await pump(
            tester,
            'en',
            NewChatScreen(draft: draft, files: [if (hasDraft) file]),
          );
          expect(find.byType(TextField), findsNothing);
          expect(find.byKey(const ValueKey('firstFilesAttach')), findsNothing);
          final create = find.text(s.chatCreate);
          if (copy != null) {
            final agent = find.text(s.chatAgent);
            Future<void> chooseAgent(String label) async {
              await tester.tap(agent);
              await tester.pumpAndSettle();
              await tester.tap(find.text(label).last);
              await tester.pumpAndSettle();
            }

            expect(find.text('Shell'), findsOneWidget);
            for (final label in ['Shell', 'Legacy', 'Viewer']) {
              if (label != 'Shell') await chooseAgent(label);
              expect(find.text(s.chatFileDestination), findsOneWidget);
              await tester.tap(create);
              await tester.pumpAndSettle();
              expect(find.byType(NewChatScreen), findsOneWidget);
              expect(rows, isEmpty);
              expect(copy.readAsStringSync(), 'Recording contents');
            }
            await chooseAgent('Claude');
            expect(find.text(s.chatFileDestination), findsNothing);
          }
          await tester.tap(create);
          await tester.pumpAndSettle();
          expect(rows.single['title'], '');
          expect(rows.single['prompt'], hasDraft ? opening : '');
          expect(rows.single['state'], 'waiting');
          expect(rows.single, isNot(contains('files')));
          expect(messages, isEmpty);

          final chat = find.byType(ChatScreen);
          final composer = find.descendant(
            of: chat,
            matching: find.byType(TextField),
          );
          expect(tester.widget<TextField>(composer).controller!.text, draft);
          expect(tester.widget<ChatScreen>(chat).files, [if (hasDraft) file]);
          if (hasDraft) {
            expect(
              find.descendant(
                of: find.byType(TalkView),
                matching: find.text(opening),
              ),
              findsOneWidget,
            );
            expect(find.text(file.name), findsOneWidget);
            expect(copy!.readAsStringSync(), 'Recording contents');
          } else {
            final id = rows.single['id'] as String;
            const text = 'My first message\nhas seven words here';
            const title = 'My first message has seven words';
            expect(agents.chat(id)!.name, isEmpty);
            await tester.enterText(composer, text);
            await tester.pump();
            await tester.tap(find.byTooltip(s.chatSendNow));
            await tester.pumpAndSettle();
            expect(find.text(title), findsOneWidget);
            expect(
              agents.chats.singleWhere((chat) => chat.id == id).name,
              title,
            );
            expect(messages.single['data'], text);
            acceptMessage.complete();
            await tester.pumpAndSettle();
            expect(find.text(title), findsOneWidget);
          }
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    for (final subchat in [true, false]) {
      testWidgets(
        subchat
            ? 'Create waits for a subchat’s inherited policy'
            : 'Create retries a failed catalog before using a remembered role',
        (tester) async {
          final agents = Agents.instance;
          final now = DateTime.now().toUtc().toIso8601String();
          final worker = {
            'id': 'w',
            'name': 'Desk',
            'seen_at': now,
            'agents': [
              {
                'id': 'claude',
                'label': 'Claude',
                'held': true,
                'rules': true,
                'subchats': true,
              },
            ],
          };
          final parent = {
            'id': 'p',
            'worker_id': 'w',
            'agent': 'claude',
            'state': 'finished',
            'title': 'Parent',
            'updated_at': now,
            'roles': ['review'],
            'allow_sets': ['safe'],
            'rules': [
              {'name': 'Manual rule', 'body': 'Old text'},
            ],
          };
          final catalogs = Completer<void>();
          final inserted = <Map<String, dynamic>>[];
          var failRoleRead = !subchat;
          final client = (await tester.runAsync(
            () async => SupabaseClient(
              'https://example.invalid',
              'anon',
              authOptions: const AuthClientOptions(autoRefreshToken: false),
              realtimeClientOptions: RealtimeClientOptions(
                transport: (_, _) => throw StateError('Realtime unavailable'),
                disconnectOnEmptyChannelsAfter: Duration.zero,
              ),
              httpClient: MockClient((request) async {
                http.Response reply(Object data, [int status = 200]) =>
                    http.Response(jsonEncode(data), status, request: request);
                switch (request.url.pathSegments.last) {
                  case 'workers':
                    return reply([worker]);
                  case 'chats':
                    if (request.method == 'POST') {
                      final row =
                          jsonDecode(request.body) as Map<String, dynamic>;
                      inserted.add(row);
                      return reply({...row, 'updated_at': now}, 201);
                    }
                    return reply([if (subchat) parent]);
                  case 'agent_rules':
                    await catalogs.future;
                    return reply([
                      {
                        'id': 'manual',
                        'name': 'Manual rule',
                        'body': 'Current text',
                      },
                      {
                        'id': 'opening',
                        'name': 'Role rule',
                        'opening': 'Review the work.',
                      },
                    ]);
                  case 'agent_allow_sets':
                    await catalogs.future;
                    return reply([
                      {'id': 'safe', 'name': 'Safe commands'},
                    ]);
                  case 'agent_roles':
                    await catalogs.future;
                    if (failRoleRead) {
                      failRoleRead = false;
                      return reply({
                        'message': 'Role catalog unavailable',
                      }, 400);
                    }
                    return reply([
                      {
                        'id': 'review',
                        'name': 'Review',
                        'rules': ['opening'],
                      },
                    ]);
                  default:
                    return reply([]);
                }
              }),
            ),
          ))!;
          agents
            ..clientForTest = client
            ..workers = [AgentWorker.fromJson(worker)]
            ..chats = [if (subchat) Chat.fromJson(parent)]
            ..rules = const []
            ..allowSets = const []
            ..roles = const [];
          addTearDown(() async {
            if (!catalogs.isCompleted) catalogs.complete();
            agents
              ..clientForTest = null
              ..chats = const []
              ..allowSets = const []
              ..roles = const [];
            await client.dispose();
          });
          if (!subchat) {
            SharedPreferences.setMockInitialValues({
              'agents_last': jsonEncode({
                'worker': 'w',
                'agent': 'claude',
                'roles': ['review'],
              }),
            });
          }
          final strings = S.forCode('en');
          await pump(tester, 'en', NewChatScreen(parent: subchat ? 'p' : null));
          await tester.tap(find.text(strings.chatCreate));
          await tester.pumpAndSettle();

          expect(inserted, isEmpty);
          expect(agents.chats.map((chat) => chat.id), [if (subchat) 'p']);
          catalogs.complete();
          await tester.pumpAndSettle();
          if (!subchat) {
            expect(inserted, isEmpty);
            expect(find.text(strings.chatSendFailed), findsOneWidget);
            await tester.pump(const Duration(seconds: 5));
            await tester.pumpAndSettle();
            await tester.tap(find.text(strings.chatCreate));
            await tester.pumpAndSettle();
          }

          final sent = inserted.single;
          expect(sent['title'], '');
          expect(sent['roles'], ['review']);
          expect(sent['prompt'], 'Review the work.');
          if (subchat) {
            expect(sent['parent_id'], 'p');
            expect(sent['allow_sets'], ['safe']);
            expect(sent['rules'], [
              {'name': 'Manual rule', 'body': 'Current text'},
            ]);
          }
          await tester.pumpWidget(const SizedBox());
        },
      );
    }

    for (final (label, remembered, useDefault) in [
      ('a cold-loaded subchat uses its inherited account', false, false),
      (
        'a remembered account survives a failed discovery and retry',
        true,
        false,
      ),
      (
        'a late account reply respects an explicit default account',
        false,
        true,
      ),
    ]) {
      testWidgets(label, (tester) async {
        final agents = Agents.instance;
        final wasLoaded = agents.loaded;
        final now = DateTime.now().toUtc().toIso8601String();
        final parent = {
          'id': 'account-parent',
          'title': 'Account parent',
          'worker_id': 'w',
          'agent': 'claude',
          'account': 'extra',
          'state': 'finished',
          'updated_at': now,
        };
        Map<String, Object> account(
          String id,
          String name, {
          bool main = false,
        }) => {
          'id': id,
          'worker_id': 'w',
          'agent': 'claude',
          'state': 'ready',
          'name': name,
          'main': main,
        };
        final main = account('main', 'Worker account', main: true);
        final extra = account('extra', 'Inherited account');
        final accountsHeld = Completer<void>();
        final inserted = <Map<String, dynamic>>[];
        var accountRequests = 0;
        var failOnce = remembered;
        final client = (await tester.runAsync(
          () async => SupabaseClient(
            'https://example.invalid',
            'anon',
            authOptions: const AuthClientOptions(autoRefreshToken: false),
            realtimeClientOptions: RealtimeClientOptions(
              transport: (_, _) => throw StateError('Realtime unavailable'),
              disconnectOnEmptyChannelsAfter: Duration.zero,
            ),
            httpClient: MockClient((request) async {
              http.Response reply(Object data, [int status = 200]) =>
                  http.Response(jsonEncode(data), status, request: request);
              switch (request.url.pathSegments.last) {
                case 'workers':
                  return reply([
                    {
                      'id': 'w',
                      'name': 'Desk',
                      'seen_at': now,
                      'agents': [
                        {
                          'id': 'claude',
                          'label': 'Claude',
                          'accounts': true,
                          'held': true,
                          'subchats': true,
                        },
                      ],
                    },
                  ]);
                case 'chats':
                  if (request.method == 'POST') {
                    final row =
                        jsonDecode(request.body) as Map<String, dynamic>;
                    inserted.add(row);
                    return reply({...row, 'updated_at': now}, 201);
                  }
                  return reply([parent]);
                case 'agent_accounts':
                  accountRequests++;
                  await accountsHeld.future;
                  if (failOnce) {
                    failOnce = false;
                    return reply({'message': 'Accounts unavailable'}, 400);
                  }
                  return reply([main, extra]);
                default:
                  return reply([]);
              }
            }),
          ),
        ))!;
        agents
          ..clientForTest = client
          ..loaded = false
          ..chats = const []
          ..workers = const []
          ..accounts = [if (useDefault) AgentAccount.fromJson(main)];
        addTearDown(() async {
          if (!accountsHeld.isCompleted) accountsHeld.complete();
          agents
            ..clientForTest = null
            ..loaded = wasLoaded
            ..chats = const []
            ..accounts = const [];
          await client.dispose();
        });
        if (remembered) {
          SharedPreferences.setMockInitialValues({
            'agents_last': jsonEncode({
              'worker': 'w',
              'agent': 'claude',
              'account': 'extra',
            }),
          });
        }

        final strings = S.forCode('en');
        await pump(tester, 'en', const AgentsScreen());
        await tester.pumpAndSettle();
        expect(find.text('Account parent'), findsOneWidget);
        expect(agents.account('extra'), isNull);
        expect(accountRequests, 1);

        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(
              builder: (_) =>
                  NewChatScreen(parent: remembered ? null : 'account-parent'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (useDefault) {
          await tester.ensureVisible(find.text(strings.chatAccount));
          await tester.pumpAndSettle();
          await tester.tap(find.text(strings.chatAccount));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Worker account').last);
          await tester.pumpAndSettle();
          accountsHeld.complete();
          await tester.pumpAndSettle();
        }

        await tester.tap(find.text(strings.chatCreate));
        await tester.pumpAndSettle();
        if (!useDefault) {
          expect(inserted, isEmpty);
          expect(accountRequests, 1, reason: 'Create joins the in-flight read');
          accountsHeld.complete();
          await tester.pumpAndSettle();
        }
        if (remembered) {
          expect(inserted, isEmpty);
          expect(find.text(strings.chatSendFailed), findsOneWidget);
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpAndSettle();
          await tester.tap(find.text(strings.chatCreate));
          await tester.pumpAndSettle();
          expect(accountRequests, 2);
        }

        expect(
          inserted.single['parent_id'],
          remembered ? null : 'account-parent',
        );
        expect(inserted.single['account'], useDefault ? null : 'extra');
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('keeps each agent\'s own permission across chats', (
      tester,
    ) async {
      // The last chat was Claude's; Codex was last begun with full access.
      SharedPreferences.setMockInitialValues({
        'agents_last': jsonEncode({
          'worker': 'worker',
          'agent': 'claude',
          'permission': 'auto',
          'agents': {
            'codex': {
              'model': null,
              'effort': null,
              'permission': 'full-access',
            },
          },
        }),
      });
      Agents.instance.workers = [
        AgentWorker(
          id: 'worker',
          name: 'Worker',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: const [
            AgentKind(
              id: 'claude',
              label: 'Claude',
              permissions: ['auto', 'manual', 'plan'],
            ),
            AgentKind(
              id: 'codex',
              label: 'Codex',
              permissions: ['on-request', 'never', 'full-access'],
            ),
          ],
        ),
      ];
      await pump(tester, 'en', const NewChatScreen());
      await tester.pumpAndSettle();
      final s = S.forCode('en');
      Future<void> pick(String row, String value) async {
        await tester.tap(find.text(row));
        await tester.pumpAndSettle();
        await tester.tap(find.text(value).last);
        await tester.pumpAndSettle();
      }

      expect(find.text('auto'), findsOneWidget);
      await pick(s.chatAgent, 'Codex');
      expect(find.text('full-access'), findsOneWidget);

      // Picked again, the chosen agent keeps what was picked on the form.
      await pick(s.chatPermission, 'never');
      await pick(s.chatAgent, 'Codex');
      expect(find.text('never'), findsOneWidget);

      // Away and back, each keeps its own.
      await pick(s.chatAgent, 'Claude');
      expect(find.text('auto'), findsOneWidget);
      await pick(s.chatAgent, 'Codex');
      expect(find.text('never'), findsOneWidget);
    });

    testWidgets("offers Caldo's own modes, the same for every agent", (
      tester,
    ) async {
      // Last begun under Claude's auto, before Caldo had its own.
      SharedPreferences.setMockInitialValues({
        'agents_last': jsonEncode({
          'worker': 'worker',
          'agent': 'claude',
          'permission': 'auto',
        }),
      });
      Agents.instance.workers = [
        AgentWorker(
          id: 'worker',
          name: 'Worker',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: const [
            AgentKind(id: 'claude', label: 'Claude', permissions: Reach.ids),
            AgentKind(id: 'codex', label: 'Codex', permissions: Reach.ids),
          ],
        ),
      ];
      await pump(tester, 'en', const NewChatScreen());
      await tester.pumpAndSettle();
      final s = S.forCode('en');
      expect(find.text(s.reachWorktree), findsOneWidget);
      expect(find.text('auto'), findsNothing);
      expect(find.byType(Divider), findsNothing);

      await tester.tap(find.text(s.chatPermission));
      await tester.pumpAndSettle();
      for (final detail in [
        s.reachReadDetail,
        s.reachAskDetail,
        s.reachWorktreeDetail,
        s.reachFullDetail,
      ]) {
        expect(find.text(detail), findsOneWidget);
      }
      await tester.tap(find.text(s.reachFull));
      await tester.pumpAndSettle();
      expect(find.text(s.reachFull), findsOneWidget);
    });

    testWidgets('shows the saved auto-resume time on re-opening the chat', (
      tester,
    ) async {
      final agents = Agents.instance;
      const id = 'auto-resume';
      final now = DateTime.now();
      final resets = now.add(const Duration(hours: 2));
      final savedAt = resets.add(const Duration(minutes: 5));
      final chat = {
        'id': id,
        'title': 'Auto-resume test chat',
        'agent': 'codex',
        'mode': 'chat',
        'state': 'limited',
        'worker_id': 'w',
        'updated_at': now.toIso8601String(),
      };
      final allowSave = Completer<void>();
      Map<String, dynamic>? scheduled;
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            http.Response response(Object? data, [int status = 200]) =>
                http.Response(jsonEncode(data), status, request: request);
            switch (request.url.pathSegments.last) {
              case 'chat_later':
                if (request.method == 'POST') {
                  await allowSave.future;
                  scheduled = {
                    ...jsonDecode(request.body) as Map<String, dynamic>,
                    'id': 1,
                    'send_at': savedAt.toUtc().toIso8601String(),
                  };
                  return response(scheduled, 201);
                }
                if (request.method == 'DELETE') {
                  scheduled = null;
                  return response([
                    {'id': 1},
                  ]);
                }
                return response([?scheduled]);
              case 'chats':
                return response([chat]);
              case 'workers':
                return response([
                  {
                    'id': 'w',
                    'name': 'Desk',
                    'seen_at': now.toIso8601String(),
                    'agents': [
                      {'id': 'codex', 'label': 'Codex', 'later': true},
                    ],
                  },
                ]);
              case 'chat_items':
                return response([
                  {
                    'id': 'limit',
                    'seq': 1,
                    'kind': 'note',
                    'body': {
                      'limit': true,
                      'resets': resets.millisecondsSinceEpoch,
                    },
                  },
                ]);
              default:
                return response([]);
            }
          }),
        ),
      ))!;
      agents.clientForTest = client;
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..chats = const [];
        await client.dispose();
      });

      final s = S.forCode('en');
      final status = find.text(
        s.chatCarryOnScheduled(LaterList.whenOf(savedAt, h24: false)),
      );
      await pump(tester, 'en', const ChatScreen(chat: id));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.chatCarryOnReset));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(status, findsNothing);

      allowSave.complete();
      await tester.pumpAndSettle();
      expect(scheduled?['key'], startsWith(CarryOn.key));
      expect(status, findsOneWidget);
      expect(find.byType(LaterList), findsNothing);

      await pump(tester, 'en', const SizedBox());
      await pump(tester, 'en', const ChatScreen(chat: id));
      await tester.pumpAndSettle();
      expect(status, findsOneWidget);

      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(scheduled, isNull);
      expect(status, findsNothing);
      expect(find.text(s.chatCarryOnReset), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('shows Codex\'s on-request chosen when none was', (
      tester,
    ) async {
      Agents.instance.workers = [
        AgentWorker(
          id: 'worker',
          name: 'Worker',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: const [
            AgentKind(
              id: 'codex',
              label: 'Codex',
              permissions: ['on-request', 'never', 'full-access'],
            ),
          ],
        ),
      ];
      await pump(tester, 'en', const NewChatScreen());
      await tester.pumpAndSettle();
      expect(find.text('on-request'), findsOneWidget);
    });

    testWidgets('the chat list marks chats that opened a pull request', (
      tester,
    ) async {
      final agents = Agents.instance;
      final previous = agents.chats;
      final previousWorkers = agents.workers;
      final now = DateTime.now().toIso8601String();
      final row = {
        'worker_id': 'pr-worker',
        'agent': 'claude',
        'state': 'finished',
        'updated_at': now,
      };
      var opened = false;
      Uri? listQuery;
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient((request) async {
            final table = request.url.pathSegments.last;
            final listing = table == 'chats';
            if (listing) listQuery = request.url;
            return http.Response(
              jsonEncode(switch (table) {
                'chats' => [
                  {
                    ...row,
                    'id': 'opened-pr',
                    'title': 'First chat',
                    'chat_pulls': [
                      if (opened) {'chat_id': 'opened-pr'},
                    ],
                  },
                  {
                    ...row,
                    'id': 'without-pr',
                    'title': 'Second chat',
                    'chat_pulls': [],
                  },
                ],
                'workers' => [
                  {'id': 'pr-worker', 'name': 'Desk', 'seen_at': now},
                ],
                _ => [],
              }),
              200,
              request: request,
            );
          }),
        ),
      ))!;
      agents.clientForTest = client;
      addTearDown(() async {
        agents
          ..clientForTest = null
          ..workers = previousWorkers
          ..chats = previous;
        await client.dispose();
      });

      await pump(
        tester,
        'en',
        const AgentsScreen(shown: AlwaysStoppedAnimation(false)),
      );
      await tester.runAsync(agents.load);
      await tester.pump();
      expect(find.text('First chat'), findsOneWidget);
      expect(find.text('Second chat'), findsOneWidget);
      expect(find.text('PR'), findsNothing);
      expect(
        listQuery?.queryParameters['select'],
        contains('chat_pulls(chat_id)'),
      );
      expect(listQuery?.queryParameters['chat_pulls.limit'], '1');

      opened = true;
      await tester.runAsync(agents.load);
      await tester.pump();
      final mark = find.text('PR');
      expect(mark, findsOneWidget);
      expect(
        tester.getCenter(mark).dy,
        closeTo(tester.getCenter(find.text('First chat')).dy, 1),
      );
      expect(find.byType(ChatScreen), findsNothing);
    });

    testWidgets('a chat profile opens its pull request in the browser', (
      tester,
    ) async {
      final client = (await tester.runAsync(
        () async => SupabaseClient(
          'https://example.invalid',
          'anon',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          realtimeClientOptions: RealtimeClientOptions(
            transport: (_, _) => throw StateError('Realtime unavailable'),
            disconnectOnEmptyChannelsAfter: Duration.zero,
          ),
          httpClient: MockClient(
            (request) async => http.Response(
              request.url.path.endsWith('/chat_pulls')
                  ? '[{"repo":"owner/project","number":42,"url":null}]'
                  : '[]',
              200,
              request: request,
            ),
          ),
        ),
      ))!;
      final agents = Agents.instance;
      agents
        ..clientForTest = client
        ..chats = [
          Chat(
            id: 'c',
            workerId: 'w',
            agent: 'claude',
            title: 'Pull request chat',
            state: ChatState.idle,
            updatedAt: DateTime.now(),
          ),
        ];
      const browser = MethodChannel('caldo/updates');
      final messenger = tester.binding.defaultBinaryMessenger;
      final opened = <MethodCall>[];
      final copied = <String>[];
      var canOpen = true;
      messenger.setMockMethodCallHandler(browser, (call) async {
        opened.add(call);
        return canOpen;
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(call.arguments['text'] as String);
        }
        return null;
      });
      addTearDown(() async {
        messenger.setMockMethodCallHandler(browser, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        agents
          ..clientForTest = null
          ..chats = const [];
        await client.dispose();
      });

      final s = S.forCode('en');
      await pump(tester, 'en', const ChatProfileScreen(chat: 'c'));
      final pulls = find.text('${s.chatPulls} 1');
      await tester.scrollUntilVisible(
        pulls,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(pulls);
      await tester.pumpAndSettle();
      final pull = find.text('#42 · owner/project');
      await tester.ensureVisible(pull);
      await tester.tap(pull);
      await tester.pump();
      expect(opened.single.method, 'open');
      expect(opened.single.arguments, {
        'url': 'https://github.com/owner/project/pull/42',
      });
      expect(copied, isEmpty);
      expect(find.text(s.chatLinkCopied), findsNothing);

      canOpen = false;
      await tester.tap(pull);
      await tester.pumpAndSettle();
      expect(opened, hasLength(2));
      expect(copied, ['https://github.com/owner/project/pull/42']);
      expect(find.text(s.chatLinkCopied), findsOneWidget);
      ScaffoldMessenger.of(tester.element(pull)).removeCurrentSnackBar();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    testWidgets(
      'a subchat profile moves the family and can clear its project',
      (tester) async {
        final s = S.forCode('en');
        final agents = Agents.instance;
        const project = AgentProject(
          id: 'work',
          name: 'Work',
          sources: ['folder:Notes'],
        );
        final moves = <Map<String, dynamic>>[];
        var refuse = false;
        final client = (await tester.runAsync(
          () async => SupabaseClient(
            'https://example.invalid',
            'anon',
            authOptions: const AuthClientOptions(autoRefreshToken: false),
            realtimeClientOptions: RealtimeClientOptions(
              transport: (_, _) => throw StateError('Realtime unavailable'),
              disconnectOnEmptyChannelsAfter: Duration.zero,
            ),
            httpClient: MockClient((request) async {
              if (request.url.path.endsWith('/chats')) {
                return http.Response(
                  jsonEncode([
                    for (final id in ['root', 'child', 'separate'])
                      {
                        'id': id,
                        'title': id,
                        'agent': 'codex',
                        'state': 'idle',
                        'updated_at': '2026-12-01T10:00:00Z',
                        'dir': '/original',
                        if (id == 'child') 'parent_id': 'root',
                        'project_id': 'before',
                        'project_name': 'Before',
                        'project_colour': 'blue',
                      },
                  ]),
                  200,
                  request: request,
                );
              }
              if (request.url.path.endsWith('/agent_projects')) {
                return http.Response(
                  jsonEncode([
                    {
                      'id': project.id,
                      'name': project.name,
                      'sources': project.sources,
                    },
                  ]),
                  200,
                  request: request,
                );
              }
              if (!request.url.path.endsWith('/rpc/set_chat_project')) {
                return http.Response('[]', 200, request: request);
              }
              final params = jsonDecode(request.body) as Map<String, dynamic>;
              moves.add(params);
              if (refuse) {
                return http.Response(
                  '{"message":"Refused"}',
                  400,
                  request: request,
                );
              }
              return http.Response(
                jsonEncode({
                  'ids': ['root', 'child', 'older'],
                  'name': params['p_project'] == null ? null : 'Work',
                  'colour': null,
                }),
                200,
                request: request,
              );
            }),
          ),
        ))!;
        agents.clientForTest = client;
        addTearDown(() async {
          agents.clientForTest = null;
          agents.chats = const [];
          await agents.load();
          await client.dispose();
        });
        await tester.runAsync(agents.load);
        await pump(tester, 'en', const ChatProfileScreen(chat: 'child'));
        Future<void> open() async {
          await tester.ensureVisible(find.text(s.chatProject));
          await tester.pumpAndSettle();
          await tester.tap(find.text(s.chatProject));
          await tester.pumpAndSettle();
        }

        Future<void> pick(String name) async {
          await open();
          await tester.tap(find.text(name).last);
          await tester.pumpAndSettle();
        }

        expect(find.text(s.chatProjectHint), findsOneWidget);
        await open();
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(moves, isEmpty);
        await pick('Work');
        expect(moves.single, {
          'p_chat': 'child',
          'p_project': 'work',
          'p_sources': ['folder:Notes'],
        });
        expect(agents.chat('child')!.projectId, 'work');
        expect(agents.chat('root')!.projectName, 'Work');
        expect(agents.chat('root')!.projectColour, isNull);
        expect(agents.chat('root')!.dir, '/original');
        expect(agents.chat('separate')!.projectId, 'before');
        expect(agents.chat('older'), isNull);
        await pick('Work');
        expect(moves, hasLength(1));
        refuse = true;
        await pick(s.chatNoProject);
        expect(find.text(s.chatProjectFailed), findsOneWidget);
        expect(agents.chat('child')!.projectId, 'work');
        ScaffoldMessenger.of(
          tester.element(find.text(s.chatProject)),
        ).removeCurrentSnackBar();
        refuse = false;
        await pick(s.chatNoProject);
        expect(moves.last, {
          'p_chat': 'child',
          'p_project': null,
          'p_sources': null,
        });
        expect(agents.chat('root')!.projectId, isNull);
        expect(agents.chat('child')!.projectName, isNull);
        expect(agents.chat('child')!.parentId, 'root');
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    for (final code in S.names.keys) {
      testWidgets('fits in ${S.names[code]}', (tester) async {
        final s = S.forCode(code);
        // Not signed in, as in a test: the tab says how to be.
        await pump(tester, code, const AgentsScreen());
        expect(find.text(s.agentsSignIn), findsOneWidget);
        expect(find.byTooltip(s.manageAgents), findsNothing);

        Agents.instance.workers = [
          AgentWorker(
            id: 'w',
            name: 'a-rather-long-computer-name',
            home: '/home/someone',
            seenAt: DateTime.now(),
            dirs: const ['/home/someone', '/home/someone/dev/src/Caldo'],
            agents: const [
              AgentKind(
                id: 'claude',
                label: 'Claude',
                models: ['fable', 'opus', 'sonnet', 'haiku'],
                efforts: ['low', 'medium', 'high', 'xhigh', 'max'],
                permissions: ['auto', 'manual', 'acceptEdits', 'plan'],
                plugins: ['clangd-lsp@claude-plugins-official'],
                skills: ['clean-code'],
                rules: true,
              ),
              AgentKind(id: 'shell', label: 'Shell', prompt: 'type'),
            ],
          ),
        ];
        const rule = AgentRule(
          id: 'r',
          name: 'Run the whole test suite before saying anything is done',
          body: 'Run `flutter test` and say what failed.',
        );
        Agents.instance.rules = const [rule];
        const kept = KeptSubscription(
          id: 'k',
          name: 'Every new pull request in the repository',
          events: ['opened', 'pushed'],
          note: 'Review it.',
        );
        const role = AgentRole(
          id: 'o',
          name: 'Reviewer of every pull request opened by the other chats',
          rules: ['r'],
          subscriptions: ['k'],
        );
        Agents.instance
          ..roles = const [role]
          ..subscriptions = const [kept];
        const caldo = AgentProject(
          id: 'p',
          name: 'Caldo, the calendar and to-do app',
          colour: 'teal',
          context: 'A calendar app in Flutter.',
          sources: ['~/dev/src/Caldo'],
        );
        const sync = AgentProject(
          id: 'q',
          name: 'Sync with the server',
          context: 'Supabase.',
          sources: ['~/notes/sync'],
        );
        Agents.instance.projects = const [caldo, sync];
        await pump(tester, code, const NewChatScreen());
        expect(find.byType(TextField), findsNothing);
        expect(find.text(s.chatCreate), findsOneWidget);
        await tester.tap(find.text(s.chatModel));
        await tester.pumpAndSettle();
        expect(find.text('opus'), findsOneWidget);
        await tester.tap(find.text('opus'));
        await tester.pumpAndSettle();
        expect(find.text('opus'), findsOneWidget);
        // The form's list, not a field's own scroll inside it.
        final list = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text(s.chatOwnFolderHint),
          300,
          scrollable: list,
        );
        await tester.tap(find.text(s.chatProject));
        await tester.pumpAndSettle();
        expect(find.text(sync.name), findsOneWidget);
        await tester.tap(find.text(sync.name));
        await tester.pumpAndSettle();
        expect(find.text(sync.name), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text(s.agentRoles),
          300,
          scrollable: list,
        );
        await tester.tap(find.text(s.agentRoles));
        await tester.pumpAndSettle();
        expect(find.text(role.name), findsOneWidget);
        expect(find.text(s.editRoles), findsOneWidget);
        // Rules are the roles' now, not the chat's.
        expect(find.text(s.editRules), findsNothing);
        await tester.tap(find.text(role.name));
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(find.text(role.name), findsOneWidget);

        await pump(tester, code, const RolesScreen());
        expect(find.text(role.name), findsOneWidget);
        expect(find.textContaining(kept.name), findsOneWidget);
        await pump(tester, code, const RoleScreen(role: role));
        expect(find.text(s.keptSubscriptions), findsOneWidget);
        expect(find.text(rule.name), findsOneWidget);
        await pump(tester, code, const KeptSubscriptionsScreen());
        expect(find.text(kept.name), findsOneWidget);
        await pump(tester, code, const SubscriptionScreen.kept(kept: kept));
        expect(find.text(s.keptSubscriptionHint), findsOneWidget);
        Agents.instance
          ..roles = const []
          ..subscriptions = const [];
        await pump(tester, code, const RolesScreen());
        expect(find.text(s.noRoles), findsOneWidget);

        await pump(tester, code, const RulesScreen());
        expect(find.text(rule.name), findsOneWidget);
        await pump(tester, code, const RuleScreen(rule: rule));
        expect(find.text(s.ruleBody.toUpperCase()), findsOneWidget);
        Agents.instance.rules = const [];
        await pump(tester, code, const RulesScreen());
        expect(find.text(s.noRules), findsOneWidget);

        await pump(tester, code, const ProjectsScreen());
        expect(find.text(sync.name), findsOneWidget);
        await pump(tester, code, const ProjectScreen(project: sync));
        expect(find.text(s.contextInstructions.toUpperCase()), findsOneWidget);
        final form = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text(sync.context),
          200,
          scrollable: form,
        );
        expect(find.text(s.contextProject.toUpperCase()), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('~/notes/sync'),
          200,
          scrollable: form,
        );
        expect(find.text('~/notes/sync'), findsWidgets);
        await pump(tester, code, const ProjectScreen());
        expect(find.text(s.newProject), findsWidgets);
        Agents.instance.projects = const [];
        await pump(tester, code, const ProjectsScreen());
        expect(find.text(s.noProjects), findsOneWidget);
      });

      testWidgets("shows a project's history in ${S.names[code]}", (
        tester,
      ) async {
        final s = S.forCode(code);
        const caldo = AgentProject(id: 'p', name: 'Caldo', context: 'Now.');
        final at = DateTime(2026, 11, 26, 12, 30);
        Agents.instance.chats = [
          Chat(
            id: 'c1aa0000',
            agent: 'claude',
            state: ChatState.idle,
            updatedAt: at,
            title: 'Release',
          ),
        ];
        addTearDown(() => Agents.instance.chats = const []);
        await pump(
          tester,
          code,
          ProjectHistoryScreen(
            project: caldo,
            versions: [
              ProjectVersion(
                id: 4,
                version: 3,
                context: 'Mine, not merged.',
                by: 'computer:desk',
                unmerged: true,
                at: at,
              ),
              ProjectVersion(
                id: 3,
                version: 3,
                context: 'Now.',
                by: 'chat:c1aa0000',
                at: at,
              ),
              ProjectVersion(
                id: 2,
                version: 2,
                context: 'Before.',
                by: 'restore',
                at: at,
              ),
              ProjectVersion(
                id: 1,
                version: 1,
                context: 'First.',
                by: 'app',
                at: at,
              ),
            ],
          ),
        );
        expect(
          find.textContaining(s.historyByComputer('desk')),
          findsOneWidget,
        );
        expect(find.textContaining(s.historyByChat('Release')), findsOneWidget);
        expect(find.textContaining(s.historyRestored), findsOneWidget);
        expect(find.textContaining(s.historyByApp), findsOneWidget);
        expect(find.textContaining(s.historyUnmerged), findsOneWidget);
        // The info now is the latest saved, not the edit kept aside.
        expect(find.textContaining(s.historyNow), findsOneWidget);
        await tester.tap(find.textContaining('Before.'));
        await tester.pumpAndSettle();
        expect(find.text('Before.'), findsOneWidget);
        expect(find.text(s.historyRestore), findsOneWidget);
        Navigator.of(tester.element(find.text('Before.'))).pop();
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('Now.'));
        await tester.pumpAndSettle();
        expect(find.text(s.historyRestore), findsNothing);
      });

      testWidgets("shows a chat's context in ${S.names[code]}", (tester) async {
        final s = S.forCode(code);
        const caldo = AgentProject(
          id: 'p',
          name: 'Caldo',
          colour: 'teal',
          context: 'A calendar app in Flutter.',
          instructions: 'Ask before a release.',
          sources: ['~/dev/src/Caldo'],
        );
        final at = DateTime(2026, 11, 26);
        final top = Chat(
          id: 'a',
          agent: 'claude',
          state: ChatState.idle,
          updatedAt: at,
          title: 'Release 2.33',
          projectId: 'p',
          context: 'Ship on Fridays only.',
        );
        final sub = Chat(
          id: 'b',
          agent: 'claude',
          state: ChatState.idle,
          updatedAt: at,
          title: 'Fix the widget',
          projectId: 'p',
          parentId: 'a',
          context: 'Only the widget.',
          notes: 'The tick is half done.',
        );
        Agents.instance
          ..projects = const [caldo]
          ..chats = [top, sub];
        addTearDown(() {
          Agents.instance
            ..projects = const []
            ..chats = const [];
        });
        // The app tells the same context the worker does.
        final told = Agents.instance.startContextOf(sub)!;
        for (final words in [
          caldo.instructions,
          caldo.context,
          top.context,
          sub.context,
          sub.notes,
        ]) {
          expect(told, contains(words));
        }
        await pump(tester, code, ChatContextScreen(chat: sub));
        expect(find.text(s.chatContext), findsOneWidget);
        expect(
          find.text(s.contextSize('≈${roughTokens(told)}')),
          findsOneWidget,
        );
        // Small: nothing suggested.
        expect(find.text(s.contextBig), findsNothing);
        expect(find.text(s.contextParents.toUpperCase()), findsOneWidget);
        expect(find.text(top.context), findsOneWidget);
        expect(find.text(caldo.instructions), findsOneWidget);
        expect(find.text(s.contextInstructionsHint('Caldo')), findsOneWidget);
        final list = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text(caldo.context),
          200,
          scrollable: list,
        );
        expect(find.text(s.contextInfoHint('Caldo')), findsOneWidget);
        // No computer on: nothing to take a CLAUDE.md from.
        expect(find.text(s.contextImport), findsNothing);
        await tester.scrollUntilVisible(
          find.text(sub.context),
          200,
          scrollable: list,
        );
        expect(find.text(sub.context), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text(sub.notes),
          200,
          scrollable: list,
        );
        expect(find.text(s.contextNotesHint), findsOneWidget);
        // The parent's is changed in the parent: a tap goes there.
        await tester.scrollUntilVisible(
          find.text(top.context),
          -200,
          scrollable: list,
        );
        await tester.ensureVisible(find.text(top.context));
        await tester.pumpAndSettle();
        await tester.tap(find.text(top.context));
        await tester.pumpAndSettle();
        expect(find.text(s.contextParents.toUpperCase()), findsNothing);
        await tester.scrollUntilVisible(
          find.text(top.context),
          200,
          scrollable: find.byType(Scrollable).last,
        );
        // To the end of the list, so the tile is whole on screen.
        await tester.drag(find.byType(ListView).last, const Offset(0, -800));
        await tester.pumpAndSettle();
        await tester.tap(find.text(top.context));
        await tester.pumpAndSettle();
        expect(find.text(s.contextOwnHint), findsWidgets);
        expect(find.byType(TextField), findsOneWidget);
        tester
            .state<NavigatorState>(find.byType(Navigator).first)
            .popUntil((r) => r.isFirst);
        await tester.pumpAndSettle();

        Agents.instance.projects = const [];
        await pump(tester, code, ChatContextScreen(chat: top));
        expect(find.text(s.contextNoProject), findsOneWidget);
      });

      testWidgets('suggests shortening a big context in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        final big = AgentProject(
          id: 'p',
          name: 'Caldo',
          context: 'One more decision kept. ' * 1600,
        );
        final chat = Chat(
          id: 'a',
          workerId: 'w',
          agent: 'claude',
          state: ChatState.idle,
          updatedAt: DateTime(2026, 11, 29),
          title: 'Release',
          projectId: 'p',
        );
        Agents.instance
          ..projects = [big]
          ..chats = [chat];
        addTearDown(() {
          Agents.instance
            ..projects = const []
            ..chats = const [];
        });
        expect(
          roughTokens(Agents.instance.startContextOf(chat)!),
          greaterThan(bigContext),
        );
        await pump(tester, code, ChatContextScreen(chat: chat));
        expect(find.text(s.contextBig), findsOneWidget);
        expect(find.text(s.contextShorten), findsOneWidget);
      });

      testWidgets("suggests briefing long project info in ${S.names[code]}", (
        tester,
      ) async {
        final s = S.forCode(code);
        final long = AgentProject(
          id: 'p',
          name: 'Caldo',
          context: List.filled(300, 'One decision, one line.').join('\n'),
        );
        const short = AgentProject(id: 'q', name: 'Notes', context: 'Brief.');
        Agents.instance.projects = [long, short];
        addTearDown(() => Agents.instance.projects = const []);
        await pump(tester, code, const ProjectsScreen());
        final tokens = NumberFormat.compact().format(
          InfoSize.of(long.context).tokens,
        );
        expect(find.text(s.infoSize('300', tokens)), findsOneWidget);
        expect(find.text(s.infoSize('1', '2')), findsOneWidget);
        // Only the long one is said to be long, and offered a brief.
        expect(find.text(s.infoLong), findsOneWidget);
        expect(find.text(s.infoBrief), findsOneWidget);
        await tester.tap(find.text(s.infoBrief));
        await tester.pumpAndSettle();
        expect(find.byType(NewChatScreen), findsOneWidget);
        final form = tester.widget<NewChatScreen>(find.byType(NewChatScreen));
        expect(form.project, 'p');
        expect(form.draft, briefMessage(long));
        expect(form.draft, contains('300 lines'));
      });

      testWidgets('sends tasks on in ${S.names[code]}', (tester) async {
        final s = S.forCode(code);
        Agents.instance.workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: DateTime.now(),
            dirs: const ['/home/someone'],
            agents: const [
              AgentKind(
                id: 'claude',
                label: 'Claude',
                models: ['opus', 'sonnet'],
                efforts: ['low', 'high'],
              ),
              // It would run a task's words as commands.
              AgentKind(id: 'shell', label: 'Shell', prompt: 'type'),
              // Told nothing first, so no use for a task.
              AgentKind(id: 'repl', label: 'Repl', prompt: 'none'),
            ],
          ),
        ];
        final provider = TaskProvider();
        addTearDown(provider.dispose);
        await pump(
          tester,
          code,
          ChangeNotifierProvider.value(
            value: provider,
            child: const NewChatScreen(
              tasks: [
                Task(
                  id: 1,
                  listId: 1,
                  title: 'Tidy the downloads',
                  createdAt: 0,
                ),
                Task(id: 2, listId: 1, title: 'Read the logs', createdAt: 0),
              ],
            ),
          ),
        );
        expect(find.text(s.sendToAgents), findsOneWidget);
        expect(find.text('Tidy the downloads'), findsOneWidget);
        expect(find.text('Read the logs'), findsOneWidget);
        expect(find.text('Claude'), findsOneWidget);
        expect(find.text('Shell'), findsNothing);
        expect(find.text('Repl'), findsNothing);
        // Each chat is titled by its task.
        expect(find.text(s.chatTitle.toUpperCase()), findsNothing);
        expect(find.text(s.chatForEach), findsOneWidget);
        final list = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text(s.chatStartEach(2)),
          300,
          scrollable: list,
        );
        // Both due already: nothing to wait for.
        expect(find.text(s.chatStartsWhenDue), findsNothing);
      });

      testWidgets('offers to start when due in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        AgentWorker worker({required bool tasks}) => AgentWorker(
          id: 'w',
          name: 'desk',
          home: '/home/someone',
          seenAt: DateTime.now(),
          dirs: const [],
          agents: [AgentKind(id: 'claude', label: 'Claude', tasks: tasks)],
        );
        final provider = TaskProvider();
        addTearDown(provider.dispose);
        final tomorrow = DateTime.now().add(const Duration(days: 1));
        Future<void> open() => pump(
          tester,
          code,
          ChangeNotifierProvider.value(
            value: provider,
            child: NewChatScreen(
              tasks: [
                Task(
                  id: 1,
                  listId: 1,
                  title: 'Renew the domain',
                  dueAt: tomorrow.millisecondsSinceEpoch,
                  createdAt: 0,
                ),
              ],
            ),
          ),
        );
        // A worker from before could never start a chat left waiting.
        Agents.instance.workers = [worker(tasks: false)];
        await open();
        expect(find.text(s.chatStartsWhenDue), findsNothing);

        Agents.instance.workers = [worker(tasks: true)];
        await open();
        expect(find.text(s.chatStartsWhenDueHint), findsOneWidget);
        expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
        await tester.tap(find.text(s.chatStartsWhenDue));
        await tester.pump();
        expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      });

      testWidgets('creates a chat without starting it in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        Agents.instance.workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: DateTime.now(),
            dirs: const [],
            agents: const [
              AgentKind(id: 'claude', label: 'Claude', held: true),
            ],
          ),
        ];
        await pump(tester, code, const NewChatScreen());
        // Never begun from the form: started from its own screen.
        expect(find.text(s.chatCreate), findsOneWidget);
        expect(find.text(s.save), findsNothing);
        expect(find.text(s.chatStartNow), findsNothing);
        expect(find.byType(TextField), findsNothing);
      });

      testWidgets('tells a chat left for later in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        final now = DateTime.now();
        Agents.instance
          ..signedInForTest = true
          ..workers = [
            AgentWorker(
              id: 'w',
              name: 'desk',
              home: '/home/someone',
              seenAt: now,
              dirs: const [],
              agents: const [AgentKind(id: 'claude', label: 'Claude')],
            ),
          ]
          ..chats = [
            Chat(
              id: 'a',
              workerId: 'w',
              agent: 'claude',
              title: 'Alpha',
              state: ChatState.waiting,
              updatedAt: now,
            ),
            Chat(
              id: 'b',
              workerId: 'w',
              agent: 'claude',
              title: 'Bravo',
              state: ChatState.waiting,
              taskUuid: 't',
              updatedAt: now,
            ),
          ];
        addTearDown(() {
          Agents.instance
            ..signedInForTest = null
            ..chats = const [];
        });
        await pump(tester, code, const AgentsScreen());
        expect(find.textContaining('${s.agentWaiting} · '), findsNWidgets(2));
      });

      testWidgets('moves a chat to another agent in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        Agents.instance.workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: DateTime.now(),
            dirs: const ['/home/someone'],
            agents: const [
              AgentKind(
                id: 'claude',
                label: 'Claude',
                models: ['opus', 'sonnet'],
                talks: true,
                settings: true,
                switches: true,
              ),
              AgentKind(
                id: 'codex',
                label: 'Codex',
                models: ['gpt-5.5'],
                talks: true,
                settings: true,
                switches: true,
              ),
              // Not spoken to in messages: no home for a chat.
              AgentKind(id: 'llama', label: 'Llama', switches: true),
            ],
          ),
        ];
        Agents.instance.chats = [
          Chat(
            id: 'c',
            workerId: 'w',
            agent: 'claude',
            title: 'Tidy the repo',
            model: 'opus',
            state: ChatState.idle,
            updatedAt: DateTime.now(),
            inChat: true,
          ),
        ];
        final saved = <Map<String, Object?>>[];
        Agents.instance.changeForTest = (_, fields) async => saved.add(fields);
        addTearDown(() {
          Agents.instance
            ..changeForTest = null
            ..chats = const []
            ..workers = const [];
        });
        await pump(tester, code, const ChatProfileScreen(chat: 'c'));
        expect(find.text(s.chatAgent), findsOneWidget);
        Future<void> pick(String agent) async {
          await tester.ensureVisible(find.text(s.chatAgent));
          await tester.tap(find.text(s.chatAgent));
          await tester.pumpAndSettle();
          await tester.tap(find.text(agent).last);
          await tester.pumpAndSettle();
        }

        await tester.ensureVisible(find.text(s.chatAgent));
        await tester.pumpAndSettle();
        await tester.tap(find.text(s.chatAgent));
        await tester.pumpAndSettle();
        expect(find.text('Codex'), findsOneWidget);
        expect(find.text('Llama'), findsNothing);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        // Asked first, as it begins afresh: let be, nothing changes.
        await pick('Codex');
        expect(find.text(s.chatSwitchHint('Claude', 'Codex')), findsOneWidget);
        await tester.tap(find.text(s.cancel));
        await tester.pumpAndSettle();
        expect(saved, isEmpty);
        expect(find.text('opus'), findsOneWidget);
        await pick('Codex');
        await tester.tap(find.text(s.chatSwitch));
        await tester.pumpAndSettle();
        // Saved at once; the old agent's model goes with it.
        expect(saved.single, containsPair('agent', 'codex'));
        expect(saved.single, containsPair('model', null));
        expect(find.text('opus'), findsNothing);
        expect(find.text(s.save), findsNothing);
      });

      testWidgets("shows a chat's profile in ${S.names[code]}", (tester) async {
        final s = S.forCode(code);
        final now = DateTime.now();
        Agents.instance.workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: now,
            dirs: const ['/home/someone'],
            agents: const [
              AgentKind(
                id: 'claude',
                label: 'Claude',
                talks: true,
                settings: true,
                compacts: true,
                subchats: true,
              ),
            ],
          ),
        ];
        Agents.instance.chats = [
          Chat(
            id: 'c',
            workerId: 'w',
            agent: 'claude',
            title: 'Fix sync on resume',
            state: ChatState.idle,
            updatedAt: now,
            createdAt: now,
            inChat: true,
          ),
          Chat(
            id: 'd',
            workerId: 'w',
            agent: 'claude',
            title: 'Write the resume test',
            state: ChatState.running,
            updatedAt: now,
            inChat: true,
            parentId: 'c',
          ),
        ];
        final feed = TalkFeed.held('c', [
          ChatItem(
            id: '1',
            seq: 1,
            kind: 'user',
            body: const {
              'text': 'The log',
              'files': [
                {'key': 'c/k', 'name': 'sync.log', 'mime': 'text/plain'},
              ],
            },
            at: now,
          ),
          ChatItem(
            id: '2',
            seq: 2,
            kind: 'text',
            body: const {
              'text':
                  'See https://example.com/a. and https://example.com/a again',
            },
            at: now,
          ),
          const ChatItem(
            id: '3',
            seq: 3,
            kind: 'tool',
            body: {'text': 'https://example.com/tool'},
          ),
        ]);
        addTearDown(() {
          feed.dispose();
          Agents.instance
            ..chats = const []
            ..workers = const [];
        });
        // Both profile headings follow the live turn ahead of the saved row.
        feed.state.value = 'finished';
        await pump(tester, code, ChatProfileScreen(chat: 'c', feed: feed));
        await tester.pumpAndSettle();
        final finished = find.text('${s.chatFinished} · Claude');
        expect(finished, findsNWidgets(2));
        feed.state.value = 'your_turn';
        await tester.pump();
        expect(finished, findsNothing);
        expect(find.text('${s.agentWaiting} · Claude'), findsNWidgets(2));
        // Large: its name, when it began and where it runs; what is done
        // to it as tiles.
        expect(
          find.widgetWithText(TextField, 'Fix sync on resume'),
          findsOneWidget,
        );
        expect(
          find.text('${s.chatBegun(Dates.time(now))} · desk · ~'),
          findsOneWidget,
        );
        for (final tile in [s.chatStop, s.chatMute, s.chatCompact]) {
          expect(find.text(tile), findsOneWidget);
        }
        expect(find.text(s.chatSubchat), findsOneWidget);
        // Its subchats first, as the list has them, then what was said.
        final list = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text(s.newSubchat),
          200,
          scrollable: list,
        );
        expect(find.text('Write the resume test'), findsOneWidget);
        expect(find.text('${s.subchats} 1'), findsOneWidget);
        final files = find.text('${s.chatFiles} 1', skipOffstage: false);
        await tester.ensureVisible(files);
        await tester.pumpAndSettle();
        await tester.tap(files);
        await tester.pumpAndSettle();
        expect(find.text('sync.log'), findsOneWidget);
        expect(find.text('${s.chatYou} · ${Dates.time(now)}'), findsOneWidget);
        // Each link once, its stop left off; a tool's output isn't said.
        // The tabs scroll sideways when they don't fit.
        final links = find.text('${s.chatLinks} 1', skipOffstage: false);
        await tester.ensureVisible(links);
        await tester.pumpAndSettle();
        await tester.tap(links);
        await tester.pumpAndSettle();
        expect(find.text('example.com/a'), findsOneWidget);
        expect(find.text('example.com/tool'), findsNothing);
        const browser = MethodChannel('caldo/updates');
        final messenger = tester.binding.defaultBinaryMessenger;
        final opened = <MethodCall>[];
        messenger.setMockMethodCallHandler(browser, (call) async {
          opened.add(call);
          return true;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(browser, null));
        await tester.tap(find.text('example.com/a'));
        await tester.pump();
        expect(opened.single.method, 'open');
        expect(opened.single.arguments, {'url': 'https://example.com/a'});
        expect(find.text(s.chatLinkCopied), findsNothing);
        // No pull requests without a server: no tab for them.
        expect(find.textContaining(s.chatPulls), findsNothing);
      });

      testWidgets("chooses a chat's permission sets in ${S.names[code]}", (
        tester,
      ) async {
        final s = S.forCode(code);
        Agents.instance.workers = [
          AgentWorker(
            id: 'w',
            name: 'desk',
            home: '/home/someone',
            seenAt: DateTime.now(),
            dirs: const ['/home/someone'],
            agents: const [
              AgentKind(
                id: 'claude',
                label: 'Claude',
                permissions: ['auto', 'default'],
                talks: true,
                settings: true,
              ),
            ],
          ),
        ];
        Agents.instance.allowSets = const [
          AllowSet(id: 'f', name: 'Flutter', rules: ['Bash(flutter test *)']),
          AllowSet(id: 'g', name: 'GitHub', rules: ['Bash(gh pr *)']),
        ];
        Agents.instance.chats = [
          Chat.fromJson({
            'id': 'c',
            'worker_id': 'w',
            'agent': 'claude',
            'state': 'idle',
            'mode': 'chat',
            'updated_at': DateTime.now().toUtc().toIso8601String(),
            'allow_sets': ['f'],
          }),
        ];
        final saved = <Map<String, Object?>>[];
        Agents.instance.changeForTest = (_, fields) async => saved.add(fields);
        addTearDown(() {
          Agents.instance
            ..changeForTest = null
            ..chats = const []
            ..workers = const []
            ..allowSets = const [];
        });
        expect(Agents.instance.chats.single.allowSets, ['f']);
        await pump(tester, code, const ChatProfileScreen(chat: 'c'));
        // Under More, among what is changed seldom.
        await tester.scrollUntilVisible(
          find.text(s.permissionSets),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Flutter'), findsOneWidget);
        await tester.tap(find.text(s.permissionSets));
        await tester.pumpAndSettle();
        await tester.tap(find.text('GitHub'));
        await tester.pumpAndSettle();
        // Saved as the sheet is left, not on each tick.
        expect(saved, isEmpty);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(saved.single, {
          'allow_sets': ['f', 'g'],
        });
        await tester.tap(find.text(s.permissionSets));
        await tester.pumpAndSettle();
        // The sets, and one opened as it is written.
        await tester.tap(find.text(s.editPermissionSets));
        await tester.pumpAndSettle();
        expect(find.text(s.permissionSets), findsOneWidget);
        await tester.tap(find.text('Flutter'));
        await tester.pumpAndSettle();
        expect(find.text(s.editPermissionSet), findsOneWidget);
        expect(find.text('Bash(flutter test *)'), findsOneWidget);
      });

      testWidgets("shows a chat's settings in ${S.names[code]}", (
        tester,
      ) async {
        final s = S.forCode(code);
        AgentWorker worker({required bool settings}) => AgentWorker(
          id: 'w',
          name: 'a-rather-long-computer-name',
          home: '/home/someone',
          seenAt: DateTime.now(),
          dirs: const ['/home/someone'],
          agents: [
            AgentKind(
              id: 'claude',
              label: 'Claude',
              models: const ['fable', 'opus', 'sonnet', 'haiku'],
              efforts: const ['low', 'medium', 'high', 'xhigh', 'max'],
              permissions: const ['auto', 'manual', 'acceptEdits', 'plan'],
              plugins: const ['clangd-lsp@claude-plugins-official'],
              skills: const ['clean-code'],
              rules: true,
              settings: settings,
            ),
          ],
        );
        Agents.instance.workers = [worker(settings: true)];
        Agents.instance.rules = const [
          AgentRule(id: 'r', name: 'Brief', body: 'Be brief, as now.'),
        ];
        Agents.instance.chats = [
          Chat(
            id: 'c',
            workerId: 'w',
            agent: 'claude',
            title: 'Tidy the repo',
            model: 'my-own-model',
            effort: 'high',
            dir: '/home/someone/dev/src/Caldo',
            permission: 'plan',
            skills: const ['gone-skill'],
            rules: const [
              (name: 'Brief', body: 'Be brief.'),
              (name: 'Old rule', body: 'Since deleted.'),
            ],
            state: ChatState.idle,
            updatedAt: DateTime.now(),
            inChat: true,
          ),
        ];
        final saved = <Map<String, Object?>>[];
        Agents.instance.changeForTest = (_, fields) async => saved.add(fields);
        addTearDown(() {
          Agents.instance
            ..changeForTest = null
            ..chats = const [];
        });
        // Opened over the chat, as its menu does.
        await pump(
          tester,
          code,
          Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const ChatProfileScreen(chat: 'c'),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        // Its profile, its name large, changed where it stands.
        expect(find.byType(ChatProfileScreen), findsOneWidget);
        expect(find.widgetWithText(TextField, 'Tidy the repo'), findsOneWidget);
        // A model written in shows as its own choice.
        expect(find.text('my-own-model'), findsOneWidget);
        final list = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text(s.chatSettingsHint('Claude')),
          100,
          scrollable: list,
        );
        // Kept, and a skill the worker no longer offers, so it can go.
        await tester.scrollUntilVisible(
          find.text('Brief, Old rule'),
          100,
          scrollable: list,
        );
        expect(find.text('gone-skill'), findsOneWidget);
        await tester.tap(find.text(s.agentRules));
        await tester.pumpAndSettle();
        expect(find.text('Old rule'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        // Where it runs, a line under the title: it can't change.
        final title = find.byType(TextField);
        await tester.scrollUntilVisible(title, -300, scrollable: list);
        expect(
          find.text('a-rather-long-computer-name · ~/dev/src/Caldo'),
          findsOneWidget,
        );
        expect(find.text(s.save), findsNothing);
        expect(find.text(s.cancel), findsNothing);
        expect(saved, isEmpty);
        // Carrying on after every limit, off as it began, saved as it is
        // turned.
        final carry = find.text(s.chatCarryOnAlways);
        final carrySwitch = find.byType(Switch);
        await tester.scrollUntilVisible(carry, 100, scrollable: list);
        await tester.ensureVisible(carry);
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(carrySwitch).value, isFalse);
        await tester.tap(carry);
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(carrySwitch).value, isTrue);
        expect(saved.single, {'carry_on': true});
        // The title, saved as the page is left.
        await tester.scrollUntilVisible(title, -300, scrollable: list);
        await tester.enterText(title, 'New chat title');
        await tester.pumpAndSettle();
        expect(find.text(s.save), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(ChatProfileScreen), findsNothing);
        expect(saved.last, containsPair('title', 'New chat title'));

        // A worker from before can't take them: said, not offered.
        Agents.instance.workers = [worker(settings: false)];
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(
          find.text(s.chatSettingsOld('a-rather-long-computer-name')),
          findsOneWidget,
        );
      });

      testWidgets("shows a chat's usage in ${S.names[code]}", (tester) async {
        final soon =
            DateTime.now()
                .add(const Duration(hours: 2))
                .millisecondsSinceEpoch /
            1000;
        final usage = ChatUsage.of({
          'model': 'claude-opus-5-5[1m]',
          'context': 812345,
          'window': 1000000,
          'input': 1234,
          'output': 98765,
          'cacheRead': 12345678,
          'cacheWrite': 234567,
          'cost': 12.3456,
          'turns': 42,
          'working': 3723000,
          'limits': [
            limitRow('five_hour', 0.91, resets: soon),
            limitRow('seven_day', 0.14, resets: soon + 86400),
            limitRow('seven_day_opus', 0.5),
          ],
          'limited': 'allowed_warning',
          'limitsAt': DateTime.now().millisecondsSinceEpoch,
        })!;
        final changes = ValueNotifier(0);
        addTearDown(changes.dispose);
        await pump(
          tester,
          code,
          Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  ChatUsageStrip(
                    usage: usage,
                    onTap: () => showChatUsage(
                      context,
                      changes: changes,
                      read: () => usage,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        final s = S.forCode(code);
        expect(find.byType(ChatUsageStrip), findsOneWidget);
        await tester.tap(find.byType(ChatUsageStrip));
        await tester.pumpAndSettle();
        expect(find.text(s.usageTitle), findsOneWidget);
        expect(find.text('81%'), findsOneWidget);
        expect(find.text('91%'), findsOneWidget);
        expect(find.text(s.usageLimitNear), findsOneWidget);
        expect(find.textContaining('Opus'), findsWidgets);
        await tester.scrollUntilVisible(
          find.text(r'$12.35'),
          100,
          scrollable: find.byType(Scrollable).last,
        );
        expect(find.text('42'), findsOneWidget);
      });

      testWidgets("lists a chat's usage in ${S.names[code]}", (tester) async {
        final usage = ChatUsage.of({
          'context': 812345,
          'window': 1000000,
          'cost': 12.3456,
          'turns': 42,
          'limits': [limitRow('five_hour', 0.91)],
        })!;
        await pump(
          tester,
          code,
          Scaffold(
            body: Center(
              child: SizedBox(width: 240, child: ChatUsageBrief(usage: usage)),
            ),
          ),
        );
        final s = S.forCode(code);
        final line = tester.widget<Text>(
          find.descendant(
            of: find.byType(ChatUsageBrief),
            matching: find.byType(Text),
          ),
        );
        expect(line.data, contains(s.usageContextShort('81%')));
        expect(line.data, contains(r'$12.35'));
        expect(line.data, contains(s.usageTurns(42)));
        // The account's limits are the strip's, not a chat's.
        expect(line.data, isNot(contains('91%')));
      });

      testWidgets('lists accounts in ${S.names[code]}', (tester) async {
        final s = S.forCode(code);
        final ahead =
            DateTime.now()
                .add(const Duration(hours: 3))
                .millisecondsSinceEpoch /
            1000;
        Agents.instance.workers = [
          AgentWorker(
            id: 'w',
            name: 'a-rather-long-computer-name',
            seenAt: DateTime.now(),
            dirs: const [],
            agents: const [
              AgentKind(id: 'claude', label: 'Claude', accounts: true),
              AgentKind(id: 'codex', label: 'Codex', accounts: true),
            ],
          ),
        ];
        AgentAccount account(
          String id,
          String agent,
          AccountState state, {
          bool main = false,
          String? url,
          String? hint,
          ChatUsage? usage,
          String? note,
        }) => AgentAccount(
          id: id,
          workerId: 'w',
          agent: agent,
          state: state,
          created: DateTime.now(),
          main: main,
          email: main ? 'someone.with.a.long.address@example.com' : null,
          plan: main ? 'max' : null,
          loginUrl: url,
          loginHint: hint,
          usage: usage,
          note: note,
        );
        Agents.instance.accounts = [
          account(
            'a',
            'claude',
            AccountState.ready,
            main: true,
            usage: ChatUsage.of({
              'limits': [
                limitRow('five_hour', 0.65, resets: ahead),
                limitRow('seven_day', 0.06, resets: ahead + 86400 * 5),
                // Its window started again since: read as nothing used.
                limitRow('seven_day_opus', 0.97, resets: 1),
              ],
              'limitsAt': DateTime.now().millisecondsSinceEpoch,
            }),
          ),
          account(
            'b',
            'claude',
            AccountState.signingIn,
            url: 'https://claude.com/cai/oauth/authorize?code=true',
          ),
          account(
            'c',
            'codex',
            AccountState.signingIn,
            url: 'https://auth.openai.com/codex/device',
            hint: 'AB12-CD3EF',
          ),
          account(
            'd',
            'codex',
            AccountState.failed,
            note: 'The sign-in was not finished within 20 minutes.',
          ),
        ];
        await pump(tester, code, const WorkersScreen());
        expect(
          find.text('someone.with.a.long.address@example.com'),
          findsOneWidget,
        );
        Finder accountIcon(String agent) => find.byWidgetPredicate(
          (widget) =>
              widget is Image &&
              widget.image is AssetImage &&
              (widget.image as AssetImage).assetName ==
                  'assets/icon/$agent.png',
        );
        expect(find.text('Claude · max'), findsOneWidget);
        expect(accountIcon('claude'), findsWidgets);
        expect(find.text('65%'), findsOneWidget);
        expect(find.text('0%'), findsOneWidget);
        expect(find.text(s.usageResetSince), findsOneWidget);
        final list = find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first;
        await tester.scrollUntilVisible(
          find.text(s.accountSend),
          100,
          scrollable: list,
        );
        expect(find.text(s.accountOpenPage), findsWidgets);
        await tester.scrollUntilVisible(
          find.text('AB12-CD3EF'),
          100,
          scrollable: list,
        );
        expect(accountIcon('codex'), findsWidgets);
        await tester.scrollUntilVisible(
          find.text(s.accountSignIn),
          100,
          scrollable: list,
        );
        expect(find.text(s.accountSignIn), findsOneWidget);

        // Chosen on a new chat's form, its limits beside its name.
        await pump(tester, code, const NewChatScreen());
        await tester.tap(find.text(s.chatAccount));
        await tester.pumpAndSettle();
        // Its limits beside its name in the sheet, the row above it too.
        expect(
          find.textContaining('someone.with.a.long.address@example.com'),
          findsNWidgets(2),
        );
        expect(find.text(s.addAccount), findsOneWidget);

        await pump(tester, code, const NewAccountScreen());
        expect(find.text('Codex'), findsOneWidget);
        expect(
          find.text(s.accountAddHint('a-rather-long-computer-name')),
          findsOneWidget,
        );
      });

      testWidgets('asks questions in ${S.names[code]}', (tester) async {
        final feed = TalkFeed.held('c', [
          const ChatItem(
            id: 'ask:r1',
            seq: 0,
            kind: 'ask',
            body: {
              'tool': 'AskUserQuestion',
              'line': 'Which colour should the badge be?',
              'choices': ['answer', 'deny'],
              'questions': [
                {
                  'question': 'Which colour should the badge be?',
                  'header': 'Colour',
                  'multiSelect': false,
                  'options': [
                    {
                      'label': 'Red, like the Sunday numbers',
                      'description':
                          'The one signal colour the calendar already has',
                    },
                    {'label': 'Grey', 'description': ''},
                  ],
                },
                {
                  'question': 'Where should it show?',
                  'header': 'Places',
                  'multiSelect': true,
                  'options': [
                    {'label': 'Schedule', 'description': ''},
                    {'label': 'Calendar', 'description': ''},
                    {'label': 'Widget', 'description': ''},
                  ],
                },
              ],
            },
          ),
        ]);
        addTearDown(feed.dispose);
        final said = <(String, String, Map<String, String>)>[];
        await pump(
          tester,
          code,
          Scaffold(
            body: TalkView(
              feed: feed,
              working: false,
              onAnswer: (item, choice, answers) =>
                  said.add((item, choice, answers)),
            ),
          ),
        );
        final s = S.forCode(code);
        Finder answer() => find.widgetWithText(FilledButton, s.chatAnswer);
        // Not until every question has an answer.
        expect(tester.widget<FilledButton>(answer()).onPressed, isNull);
        await tester.tap(find.text('Grey'));
        await tester.tap(find.text('Red, like the Sunday numbers'));
        await tester.tap(find.text('Widget'));
        await tester.tap(find.text('Schedule'));
        await tester.pump();
        expect(tester.widget<FilledButton>(answer()).onPressed, isNotNull);
        // Words of one's own, after the options picked.
        await tester.tap(find.text(s.chatOther).last);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Board too');
        await tester.tap(find.text(s.save));
        await tester.pumpAndSettle();
        await tester.tap(answer());
        expect(said, hasLength(1));
        expect((said.single.$1, said.single.$2), ('ask:r1', 'answer'));
        expect(said.single.$3, {
          'Which colour should the badge be?': 'Red, like the Sunday numbers',
          'Where should it show?': 'Schedule, Widget, Board too',
        });
      });

      testWidgets('draws a chat in ${S.names[code]}', (tester) async {
        final feed = TalkFeed.held('c', [
          const ChatItem(
            id: 'u',
            seq: 0,
            kind: 'user',
            body: {
              'text': 'How many files are there?',
              'files': [
                {
                  'name': 'a photo with a rather long name of its own.jpg',
                  'mime': 'image/jpeg',
                  'size': 2202010,
                },
                {'name': 'notes.txt', 'mime': 'text/plain', 'size': 12},
              ],
            },
          ),
          const ChatItem(
            id: 't',
            seq: 1,
            kind: 'tool',
            body: {
              'name': 'Bash',
              'line': 'ls -A | wc -l; ls -la --color=never /a/rather/long/path',
              'output': '3',
              'done': true,
            },
          ),
          const ChatItem(
            id: 'k',
            seq: 2,
            kind: 'thinking',
            body: {'text': 'Counting.'},
          ),
          const ChatItem(
            id: 'a',
            seq: 3,
            kind: 'text',
            body: {
              'text':
                  '## Files\n\nThere are **3**: `a`, `b` and `c`.\n\n'
                  '- one\n- two\n  carried on\n1. first\n\n'
                  '> quoted\n\n'
                  '| name | size |\n|---|---|\n| a | 0 |\n\n'
                  '```sh\nls -la --color=never /a/rather/long/path/to/look/in\n```',
            },
          ),
          const ChatItem(
            id: 'q',
            seq: 4,
            kind: 'ask',
            body: {
              'tool': 'Write',
              'line': '/home/someone/dev/src/Caldo/lib/a_long_file_name.dart',
              'detail': 'hi',
              'choices': ['allow', 'always', 'deny'],
            },
          ),
          const ChatItem(
            id: 'n',
            seq: 5,
            kind: 'note',
            body: {'text': 'Context compacted.'},
          ),
          const ChatItem(
            id: 'm',
            seq: 6,
            kind: 'user',
            body: {
              'text': 'Do the tests pass?',
              'sender': {
                'chat': 'abcd1234-ffff',
                'title': 'Planning the release of the next version, at length',
                'waits': true,
              },
            },
          ),
        ]);
        addTearDown(feed.dispose);
        await pump(
          tester,
          code,
          Scaffold(
            body: TalkView(feed: feed, working: true, onAnswer: (_, _, _) {}),
          ),
        );
        final s = S.forCode(code);
        // Another chat's message says whose it is, cut to a line.
        expect(
          find.text(
            s.chatFrom('Planning the release of the next version, at length'),
          ),
          findsOneWidget,
        );
        expect(find.text(s.chatAllow), findsOneWidget);
        expect(find.text(s.chatRunning), findsOneWidget);
        // Opened at the foot: the tool is above, scrolled to.
        await tester.scrollUntilVisible(
          find.text('Bash'),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Bash'));
        await tester.pump();
        expect(find.text('3'), findsWidgets);
        // The files sent with the first message, by name, over its words.
        await tester.scrollUntilVisible(
          find.text('notes.txt'),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          tester.getTopLeft(find.text('notes.txt')).dy,
          lessThan(
            tester.getTopLeft(find.text('How many files are there?')).dy,
          ),
        );
      });

      testWidgets(
        'offers to carry on after the usage limit in ${S.names[code]}',
        (tester) async {
          const colour = Color(0xFF5C4024);
          final previous = Look.current;
          Look.current = previous.withColour(
            Surface.usageLimit,
            Brightness.dark,
            colour,
          );
          addTearDown(() => Look.current = previous);
          final resets = DateTime.now().add(const Duration(hours: 2));
          final said = [
            const ChatItem(
              id: 'u',
              seq: 0,
              kind: 'user',
              body: {'text': 'Go on.'},
            ),
            ChatItem(
              id: 'l1',
              seq: 1,
              kind: 'note',
              body: {
                'text': 'Stopped at the usage limit.',
                'limit': true,
                'resets': resets.millisecondsSinceEpoch,
              },
            ),
          ];
          final asked = <String>[];
          Future<void> show(
            List<ChatItem> items, {
            DateTime? carryOnAt,
            bool savingCarryOn = false,
          }) async {
            final feed = TalkFeed.held('c', items);
            addTearDown(feed.dispose);
            await pump(
              tester,
              code,
              Scaffold(
                body: TalkView(
                  feed: feed,
                  working: false,
                  onAnswer: (_, _, _) {},
                  onCarry: (item) => asked.add(item.id),
                  carryOnAt: carryOnAt,
                  savingCarryOn: savingCarryOn,
                  usage: ChatUsage(
                    limits: [
                      UsageLimit(name: 'five_hour', used: 1, resets: resets),
                    ],
                  ),
                ),
              ),
            );
          }

          await show(said);
          final s = S.forCode(code);
          // Which limit, and when it resets.
          expect(find.text(s.chatLimitTitle), findsOneWidget);
          expect(find.textContaining(s.usageFiveHours), findsOneWidget);
          final card = find.ancestor(
            of: find.text(s.chatLimitTitle),
            matching: find.byWidgetPredicate(
              (w) => w is SurfaceBox && w.surface == Surface.usageLimit,
            ),
          );
          expect(
            SurfaceBox.drawnOf(tester.element(card), Surface.usageLimit).colour,
            colour,
          );
          // Not asked for until switched on.
          final row = find.text(s.chatCarryOnReset);
          expect(row, findsOneWidget);
          expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
          expect(asked, isEmpty);
          await tester.tap(find.byType(Switch));
          expect(asked, ['l1']);

          await show(said, savingCarryOn: true);
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          await tester.tap(row);
          expect(asked, ['l1']);

          final at = CarryOn.at(resets, DateTime.now());
          final scheduled = find.text(
            s.chatCarryOnScheduled(LaterList.whenOf(at, h24: false)),
          );
          await show(said, carryOnAt: at);
          expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
          expect(scheduled, findsOneWidget);
          await tester.tap(find.byType(Switch));
          expect(asked, ['l1', 'l1']);

          await show(said);
          expect(scheduled, findsNothing);
          await show(
            said,
            carryOnAt: DateTime.now().subtract(const Duration(minutes: 1)),
          );
          expect(find.text(s.chatCarryOnWaiting), findsOneWidget);

          // Once it carried on, or the user wrote again, it is only said;
          // the words it was told to carry on with aren't drawn as theirs.
          await show([
            ...said,
            const ChatItem(
              id: 'u2',
              seq: 2,
              kind: 'user',
              body: {'text': CarryOn.words},
            ),
          ]);
          expect(
            find.byIcon(Icons.pause_circle_outline_rounded),
            findsOneWidget,
          );
          expect(find.text(s.chatAtLimit), findsOneWidget);
          expect(find.text(s.chatCarriedOn), findsOneWidget);
          expect(find.text(CarryOn.words), findsNothing);
          expect(row, findsNothing);
          expect(find.byType(Switch), findsNothing);

          // Nor those it is told after its program was cut off.
          await show([
            ...said,
            const ChatItem(
              id: 'u3',
              seq: 2,
              kind: 'user',
              body: {'text': CutOff.words},
            ),
          ]);
          expect(find.text(s.chatCarriedOnCut), findsOneWidget);
          expect(find.text(CutOff.words), findsNothing);
        },
      );

      testWidgets('lists what is left for later in ${S.names[code]}', (
        tester,
      ) async {
        final now = DateTime.now();
        final soon = LaterLine(
          id: 1,
          text: 'Carry on with the migration and run every test after it\nok',
          at: now.add(const Duration(minutes: 30)),
        );
        final later = LaterLine(
          id: 2,
          text: 'Go on.',
          at: DateTime(now.year, now.month, now.day + 3, 9),
        );
        LaterLine? tapped, deleted;
        await pump(
          tester,
          code,
          Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: LaterList(
                lines: [soon, later],
                onTap: (l) => tapped = l,
                onDelete: (l) => deleted = l,
              ),
            ),
          ),
        );
        // Only its first line, and a day named when it is not today.
        expect(find.textContaining('every test'), findsOneWidget);
        expect(find.textContaining('\nok'), findsNothing);
        expect(
          find.text(LaterList.whenOf(later.at, h24: false)),
          findsOneWidget,
        );
        await tester.tap(find.text('Go on.'));
        expect(tapped, later);
        await tester.tap(find.byIcon(Icons.close_rounded).first);
        expect(deleted, soon);
      });

      testWidgets('shows three chat statuses in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        final now = DateTime.now();
        Chat chat(String id, String title, ChatState state) => Chat(
          id: id,
          workerId: 'w',
          agent: 'claude',
          title: title,
          state: state,
          note: state == ChatState.finished ? 'Finished the work.' : null,
          updatedAt: now,
        );
        Agents.instance
          ..signedInForTest = true
          ..workers = [
            AgentWorker(
              id: 'w',
              name: 'desk',
              home: '/home/someone',
              seenAt: now,
              dirs: const [],
              agents: const [AgentKind(id: 'claude', label: 'Claude')],
            ),
          ]
          ..chats = [
            chat('a', 'Alpha', ChatState.idle),
            chat('b', 'Bravo', ChatState.running),
            chat('c', 'Charlie', ChatState.asking),
            chat('d', 'Delta', ChatState.finished),
            chat('e', 'Echo', ChatState.yourTurn),
            chat('f', 'Foxtrot', ChatState.limited),
          ];
        addTearDown(() {
          Agents.instance
            ..signedInForTest = null
            ..chats = const [];
        });
        await pump(tester, code, const AgentsScreen());
        expect(find.textContaining('${s.chatRunning} · '), findsOneWidget);
        expect(find.textContaining('${s.chatFinished} · '), findsOneWidget);
        expect(find.textContaining('${s.agentWaiting} · '), findsNWidgets(4));
        expect(find.text(s.chatLimited), findsOneWidget);
        final context = tester.element(find.text('Alpha'));
        for (final state in ChatState.values) {
          final label = switch (state) {
            ChatState.asked || ChatState.running => s.chatRunning,
            ChatState.finished || ChatState.ended => s.chatFinished,
            _ => s.agentWaiting,
          };
          expect(
            chatInfoLine(
              context,
              chat('sample', 'Sample', state),
            ).toPlainText(),
            '$label · Claude',
            reason: state.name,
          );
        }
        for (final (title, mark) in [
          ('Delta', find.byIcon(Icons.done_all_rounded)),
          ('Foxtrot', find.byType(LimitRing)),
        ]) {
          final card = find.ancestor(
            of: find.text(title),
            matching: find.byType(InkWell),
          );
          final found = find.descendant(of: card, matching: mark);
          expect(found, findsOneWidget);
          // In the corner of its agent's logo, as a messenger marks who
          // is online.
          final logo = tester.getRect(
            find.descendant(of: card, matching: find.byType(Image)),
          );
          final at = tester.getCenter(found);
          expect(at.dx, greaterThan(logo.center.dx));
          expect(at.dy, greaterThan(logo.center.dy));
        }
        // Finished, it still takes a message: its program runs.
        expect(chat('d', 'Delta', ChatState.finished).live, isTrue);
        expect(chat('e', 'Echo', ChatState.yourTurn).live, isTrue);
      });

      testWidgets('picks out chats in ${S.names[code]}', (tester) async {
        final s = S.forCode(code);
        final now = DateTime.now();
        final previous = Look.current;
        const highlight = Color(0x40365E78);
        Look.current = previous.withColour(
          Surface.chatSelection,
          Brightness.dark,
          highlight,
        );
        addTearDown(() => Look.current = previous);
        Agents.instance
          ..signedInForTest = true
          ..workers = [
            AgentWorker(
              id: 'w',
              name: 'desk',
              home: '/home/someone',
              seenAt: now,
              dirs: const [],
              agents: const [AgentKind(id: 'claude', label: 'Claude')],
            ),
          ]
          ..chats = Chat.listOrder([
            Chat(
              id: 'a',
              workerId: 'w',
              agent: 'claude',
              title: 'Alpha',
              state: ChatState.idle,
              updatedAt: now,
            ),
            Chat(
              id: 'b',
              workerId: 'w',
              agent: 'claude',
              title: 'Bravo',
              state: ChatState.ended,
              updatedAt: now.subtract(const Duration(days: 2)),
              pinnedAt: now,
            ),
            Chat(
              id: 'c',
              workerId: 'w',
              agent: 'claude',
              title: 'Charlie',
              state: ChatState.ended,
              updatedAt: now.subtract(const Duration(days: 1)),
            ),
          ]);
        addTearDown(() {
          Agents.instance
            ..signedInForTest = null
            ..chats = const [];
        });
        // The pinned one on top, older though it is.
        expect([for (final c in Agents.instance.chats) c.id], ['b', 'a', 'c']);

        await pump(tester, code, const AgentsScreen());
        expect(
          tester.getTopLeft(find.text('Bravo')).dy,
          lessThan(tester.getTopLeft(find.text('Alpha')).dy),
        );
        final pin = find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == s.chatPinned,
        );
        const fill = ShapeDecoration(color: highlight, shape: StadiumBorder());
        final pill = find.byWidgetPredicate(
          (w) => w is DecoratedBox && w.decoration == fill,
        );
        expect(pill, findsOneWidget);
        expect(find.descendant(of: pill, matching: pin), findsOneWidget);
        final day = Dates.shortDay(Agents.instance.chats.first.updatedAt);
        expect(
          find.descendant(of: pill, matching: find.text(day)),
          findsOneWidget,
        );

        // No hairlines between the chats.
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is DecoratedBox &&
                w.decoration is BoxDecoration &&
                (w.decoration as BoxDecoration).shape != BoxShape.circle &&
                (w.decoration as BoxDecoration).border != null,
          ),
          findsNothing,
        );

        // A picked chat is marked as Telegram marks one: a tick on green
        // in its logo's corner, its row left uncoloured; the rest keep
        // their state marks.
        final ticks = find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).color == const Color(0xFF78BF55),
        );
        expect(ticks, findsNothing);
        await tester.longPress(find.text('Alpha'));
        await tester.pump();
        expect(find.text(s.selectedCount(1)), findsOneWidget);
        expect(Selection.anyActive, isTrue);
        expect(ticks, findsOneWidget);
        expect(
          find.descendant(
            of: find.ancestor(
              of: find.text('Alpha'),
              matching: find.byType(InkWell),
            ),
            matching: ticks,
          ),
          findsOneWidget,
        );
        expect(
          tester
              .element(find.text('Alpha'))
              .findAncestorWidgetOfExactType<Material>()!
              .color,
          Colors.transparent,
        );
        expect(find.byTooltip(s.chatPin), findsOneWidget);
        // Alpha's program runs: it can be stopped.
        expect(find.byTooltip(s.chatStop), findsOneWidget);
        expect(find.byTooltip(s.delete), findsOneWidget);

        // A tap picks now, rather than opening the chat.
        await tester.tap(find.text('Bravo'));
        await tester.pump();
        expect(find.text(s.selectedCount(2)), findsOneWidget);
        expect(find.byType(ChatScreen), findsNothing);
        expect(find.byTooltip(s.chatPin), findsOneWidget);

        await tester.tap(find.text('Alpha'));
        await tester.pump();
        // Only pinned ones left: they can be let go of; none to stop.
        expect(find.byTooltip(s.chatUnpin), findsOneWidget);
        expect(find.byTooltip(s.chatStop), findsNothing);

        await tester.tap(find.byTooltip(s.chatSelectAll));
        await tester.pump();
        expect(find.text(s.selectedCount(3)), findsOneWidget);
        expect(ticks, findsNWidgets(3));
        expect(find.byTooltip(s.chatSelectAll), findsNothing);

        await tester.tap(find.byTooltip(s.delete));
        await tester.pumpAndSettle();
        expect(find.text(s.deleteChatsQuestion(3)), findsOneWidget);
        expect(
          find.text('${s.deleteChatSubchats} ${s.cannotBeUndone}'),
          findsOneWidget,
        );
        await tester.tap(find.text(s.cancel));
        await tester.pumpAndSettle();

        expect(find.byType(Dialog), findsNothing);
        expect(find.text(s.selectedCount(3)), findsOneWidget);

        // Back puts them down, and stays on the tab.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text(s.agents), findsOneWidget);
        expect(Selection.anyActive, isFalse);
        expect(find.byTooltip(s.delete), findsNothing);
      });

      testWidgets('begins a subchat as its parent in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        final now = DateTime.now();
        Agents.instance
          ..signedInForTest = true
          ..workers = [
            for (final (id, name) in [('w', 'desk'), ('x', 'laptop')])
              AgentWorker(
                id: id,
                name: name,
                home: '/home/someone',
                seenAt: now,
                dirs: const [],
                agents: [
                  AgentKind.fromJson({
                    'id': 'claude',
                    'label': 'Claude',
                    'models': ['opus', 'sonnet'],
                    'efforts': ['low', 'high'],
                    'permissions': ['auto', 'plan'],
                    'rules': true,
                    'talks': true,
                    'subchats': true,
                  }),
                  AgentKind.fromJson({
                    'id': 'shell',
                    'label': 'Shell',
                    'prompt': 'type',
                  }),
                ],
              ),
          ]
          ..roles = const [
            AgentRole(id: 'r', name: 'PR'),
            AgentRole(id: 'q', name: 'Quiet'),
          ]
          ..chats = [
            Chat(
              id: 'p',
              workerId: 'x',
              agent: 'claude',
              title: 'Build the release',
              model: 'sonnet',
              effort: 'high',
              permission: 'plan',
              roles: const ['r'],
              state: ChatState.finished,
              updatedAt: now,
              inChat: true,
            ),
          ];
        addTearDown(() {
          Agents.instance
            ..signedInForTest = null
            ..roles = const []
            ..workers = const []
            ..chats = const [];
        });
        await pump(tester, code, const NewChatScreen(parent: 'p'));
        // Tall enough to build the whole form.
        tester.view.physicalSize = const Size(960, 9000);
        await tester.pump();
        expect(find.text(s.newSubchat), findsOneWidget);
        expect(find.text(s.chatCreate), findsOneWidget);
        expect(find.text(s.save), findsNothing);
        expect(find.text('Build the release'), findsOneWidget);
        expect(find.text(s.subchatHint), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        // On its parent's computer and in its folder: neither is chosen.
        expect(find.text(s.chatWorker), findsNothing);
        expect(find.text(s.chatProject), findsNothing);
        // Not the shell, which would run the words it is told.
        expect(find.text('Shell'), findsNothing);
        // Its parent's choices, each its row's value.
        expect(find.text('Claude'), findsOneWidget);
        expect(find.text('high'), findsOneWidget);
        expect(find.text('low'), findsNothing);
        expect(find.text('plan'), findsOneWidget);
        expect(find.text('auto'), findsNothing);
        expect(find.text('PR'), findsOneWidget);
        expect(find.text('Quiet'), findsNothing);
      });

      testWidgets('lists subchats under their parent in ${S.names[code]}', (
        tester,
      ) async {
        final s = S.forCode(code);
        final now = DateTime.now();
        Chat chat(String id, String title, {String? parent, int ago = 0}) =>
            Chat(
              id: id,
              workerId: 'w',
              agent: 'claude',
              title: title,
              parentId: parent,
              usage: id == 'a'
                  ? const ChatUsage(
                      context: 800,
                      window: 1000,
                      limits: [UsageLimit(name: 'five_hour', used: 0.62)],
                    )
                  : null,
              // Ended: nothing to size or read on a server.
              state: ChatState.ended,
              updatedAt: now.subtract(Duration(minutes: ago)),
            );
        Agents.instance
          ..signedInForTest = true
          ..workers = [
            AgentWorker(
              id: 'w',
              name: 'desk',
              seenAt: now,
              dirs: const [],
              agents: const [
                AgentKind(
                  id: 'claude',
                  label: 'Claude',
                  models: ['opus', 'sonnet'],
                  settings: true,
                  subchats: true,
                ),
              ],
            ),
          ]
          ..chats = Chat.listOrder([
            chat('a', 'Alpha', ago: 5),
            chat('b', 'Bravo', ago: 1),
            chat('a1', 'Alpha one', parent: 'a', ago: 3),
            chat('a11', 'Alpha grandchild', parent: 'a1', ago: 2),
          ]);
        addTearDown(() {
          Agents.instance
            ..signedInForTest = null
            ..workers = const []
            ..chats = const [];
        });
        await pump(tester, code, const AgentsScreen());
        double top(String text) => tester.getTopLeft(find.text(text)).dy;
        double left(String text) => tester.getTopLeft(find.text(text)).dx;
        expect(top('Alpha one'), greaterThan(top('Alpha')));
        expect(left('Alpha one'), greaterThan(left('Alpha')));
        expect(left('Alpha grandchild'), greaterThan(left('Alpha one')));
        // Tied to its chat by a line, not an arrow.
        expect(
          find.byIcon(Icons.subdirectory_arrow_right_rounded),
          findsNothing,
        );
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is CustomPaint &&
                w.painter.runtimeType.toString() == '_FamilyPainter',
          ),
          // The parent, its child and its grandchild share the connector.
          findsNWidgets(3),
        );

        // Folded under its parent's logo, and unfolded again by the count.
        await tester.tap(find.byIcon(Icons.expand_less_rounded).first);
        await tester.pump();
        expect(find.text('Alpha one'), findsNothing);
        expect(find.text('Alpha grandchild'), findsNothing);
        await tester.tap(find.text('+2'));
        await tester.pump();
        expect(find.text('Alpha one'), findsOneWidget);
        expect(find.text('Alpha grandchild'), findsOneWidget);

        // Opened, a subchat names the chat it is part of, and that chat
        // its subchats.
        await pump(tester, code, const ChatScreen(chat: 'a1'));
        expect(find.text('Alpha'), findsOneWidget);
        await pump(tester, code, const ChatScreen(chat: 'a'));
        expect(find.text('Alpha one'), findsOneWidget);
        // Another begun beside them, not from the menu.
        expect(find.text(s.newSubchat), findsOneWidget);
        // Its head three islands: back, its name, its settings and ⋮.
        final settings = find.byTooltip(s.chatSettings);
        final gear = find.descendant(
          of: settings,
          matching: find.byType(SettingsGlyph),
        );
        expect(gear, findsOneWidget);
        expect(tester.widget<SettingsGlyph>(gear).selected, isFalse);
        expect(tester.getSize(gear), const Size.square(24));
        expect(
          find.ancestor(of: settings, matching: find.byType(Island)),
          findsOneWidget,
        );
        expect(
          find.ancestor(of: find.text('Alpha'), matching: find.byType(Island)),
          findsOneWidget,
        );

        Finder revealFor(Finder child) =>
            find.ancestor(of: child, matching: find.byType(ClipRRect)).first;
        RRect outlineOf(Finder reveal) =>
            (tester.renderObject(reveal).debugLayer! as ClipRRectLayer)
                .clipRRect!;
        Rect openingOf(Finder reveal) => outlineOf(reveal).outerRect;

        final usage = find.byType(ChatUsageStrip);
        final usageIsland = tester.getRect(usage);
        await tester.tap(usage);
        await tester.pump();
        final details = find.text(s.usageTitle);
        final usageReveal = revealFor(details);
        void checkUsageCorners() {
          final outline = outlineOf(usageReveal);
          final radius = Radius.circular(usageIsland.shortestSide / 2);
          expect(outline.outerRect.topLeft, usageIsland.topLeft);
          expect(outline.outerRect.topRight, usageIsland.topRight);
          expect(outline.tlRadius, radius);
          expect(outline.trRadius, radius);
        }

        expect(openingOf(usageReveal), usageIsland);
        await tester.pump(const Duration(milliseconds: 60));
        checkUsageCorners();
        expect(openingOf(usageReveal).height, greaterThan(usageIsland.height));
        await tester.pumpAndSettle();
        checkUsageCorners();
        expect(tester.getTopLeft(details).dy, lessThan(usageIsland.bottom));
        expect(find.text('80%'), findsOneWidget);
        expect(find.text('62%'), findsOneWidget);
        await tester.tapAt(const Offset(2, 2));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        checkUsageCorners();
        await tester.pumpAndSettle();
        expect(details, findsNothing);

        final addSubchat = find.text(s.newSubchat);
        final subchatPill = find.ancestor(
          of: addSubchat,
          matching: find.byType(Island),
        );
        await tester.ensureVisible(subchatPill);
        await tester.pumpAndSettle();
        final subchatIsland = tester.getRect(subchatPill);
        await tester.tap(addSubchat);
        await tester.pump();
        await tester.pump();
        final form = find.byType(NewChatScreen);
        final formReveal = revealFor(form);
        expect(openingOf(formReveal), subchatIsland);
        await tester.pump(const Duration(milliseconds: 60));
        expect(openingOf(formReveal).height, greaterThan(subchatIsland.height));
        await tester.pumpAndSettle();
        expect(tester.widget<ClipRRect>(formReveal).clipBehavior, Clip.none);
        Navigator.of(tester.element(form)).pop();
        await tester.pumpAndSettle();
        expect(form, findsNothing);

        // Settings expands from the pill without resizing the page layout.
        final phoneSize = tester.view.physicalSize;
        tester.view.physicalSize = Size(2880, phoneSize.height);
        await tester.pumpAndSettle();
        final settingsIsland = find.ancestor(
          of: settings,
          matching: find.byType(Island),
        );
        final controls = tester.getRect(settingsIsland);
        await tester.tap(settings);
        await tester.pump();
        await tester.pump();
        final profile = find.byType(ChatProfileScreen);
        final reveal = revealFor(profile);
        Rect opening() => openingOf(reveal);

        expect(opening(), controls);
        await tester.pump(const Duration(milliseconds: 60));
        expect(opening().width, greaterThan(controls.width));
        expect(opening().height, lessThan(tester.getSize(profile).height));
        await tester.pumpAndSettle();
        expect(tester.widget<ClipRRect>(reveal).clipBehavior, Clip.none);
        // The covered chat lays out at the new width when it comes back.
        tester.view.physicalSize = phoneSize;
        await tester.pumpAndSettle();
        Navigator.of(tester.element(profile)).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        final resizedControls = tester.getRect(settingsIsland);
        expect(resizedControls.right, lessThan(controls.left));
        expect(
          opening(),
          Rect.lerp(
            resizedControls,
            Offset.zero & tester.getSize(reveal),
            Curves.easeOutCubic.transform(0.5),
          ),
        );
        await tester.pumpAndSettle();
        expect(profile, findsNothing);

        // The popup starts as the island and expands without scaling its rows.
        final more = find.byTooltip(s.chatMore);
        final island = tester.getRect(
          find.ancestor(of: more, matching: find.byType(Island)),
        );
        await tester.tap(more);
        await tester.pump();
        final menuClip = revealFor(find.text(s.chatMute));
        RRect menuOutline() =>
            (tester.renderObject(menuClip).debugLayer! as ClipRRectLayer)
                .clipRRect!
                .shift(tester.getTopLeft(menuClip));

        final pill = menuOutline();
        expect(pill.outerRect, island);
        final radius = Radius.circular(island.shortestSide / 2);
        expect(pill.trRadius, radius);
        expect(pill.contains(island.center), isTrue);
        expect(pill.contains(island.topLeft + const Offset(5, 5)), isFalse);
        final rowSize = tester.getSize(find.text(s.chatMute));
        await tester.pump(const Duration(milliseconds: 50));
        expect(menuOutline().trRadius, radius);
        final growing = menuOutline().outerRect;
        expect(growing.topRight, island.topRight);
        expect(growing.width, greaterThan(island.width));
        expect(growing.height, greaterThan(island.height));
        expect(tester.getSize(find.text(s.chatMute)), rowSize);
        await tester.pumpAndSettle();
        final menu = tester.getRect(menuClip);
        final open = menuOutline();
        expect(open.outerRect, menu);
        expect(open.trRadius, radius);
        expect(open.contains(menu.topLeft + const Offset(5, 5)), isFalse);
        expect(open.contains(menu.topLeft + const Offset(12, 12)), isTrue);
        expect(menu.topRight, island.topRight);
        expect(menu.height, greaterThan(growing.height));
        // Ended: started again from the menu, as from under the chat.
        expect(find.text(s.chatAgain), findsNWidgets(2));
        expect(find.text(s.chatMute), findsOneWidget);
        expect(find.textContaining(s.chatTextSize), findsOneWidget);
        expect(find.text(s.chatDelete), findsOneWidget);
        final screen = tester.getSize(find.byType(ChatScreen));
        final mute = tester.getRect(
          find.ancestor(
            of: find.text(s.chatMute),
            matching: find.byType(PopupMenuItem<VoidCallback>),
          ),
        );
        expect(mute.top, lessThan(screen.height / 3));
        expect(mute.right, greaterThan(screen.width - 24));
        // The text size steps there without closing it.
        final size = find.textContaining(s.chatTextSize);
        final was = tester.widget<Text>(size).data;
        // By its icon: in Ukrainian Bigger and More are one word.
        await tester.tap(find.widgetWithIcon(IconButton, Icons.add_rounded));
        await tester.pumpAndSettle();
        expect(tester.widget<Text>(size).data, isNot(was));
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        // What it runs with, under its name, opens the three most changed.
        await tester.tap(find.byIcon(Icons.expand_more_rounded));
        await tester.pumpAndSettle();
        expect(find.text(s.chatModel), findsOneWidget);
        expect(find.text(s.chatDefault), findsOneWidget);
        expect(find.text(s.chatAllSettings), findsOneWidget);
      });
    }
  });
}
