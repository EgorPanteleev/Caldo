import 'package:caldo/l10n/strings.dart';
import 'package:caldo_worker/models/task.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/theme/effects.dart' show Effect, EffectKind, Surface;
import 'package:caldo/theme/look.dart';
import 'package:caldo/widgets/chat_attachment_picker.dart';
import 'package:caldo/widgets/chat_composer.dart';
import 'package:caldo/widgets/keyboard_gap.dart';
import 'package:caldo/widgets/chat_send_surface.dart';
import 'package:caldo/widgets/surface_box.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const inputKey = ValueKey('composer-input');
  final s = S.forCode('en');
  late TextEditingController input;
  late FocusNode focus;
  late UndoHistoryController undo;

  setUp(() {
    input = TextEditingController();
    focus = FocusNode();
    undo = UndoHistoryController();
    addTearDown(input.dispose);
    addTearDown(focus.dispose);
    addTearDown(undo.dispose);
  });

  Widget host({
    AppAccent? accent,
    Widget? contextBar,
    List<Attachment> files = const [],
    bool sending = false,
    bool flush = false,
    VoidCallback? onAttach,
    VoidCallback? onStart,
    VoidCallback? onStop,
    required VoidCallback onSend,
    ValueChanged<Attachment>? onUnattach,
  }) => MaterialApp(
    theme: AppTheme.dark(accent ?? AppAccent.presets.first),
    locale: const Locale('en'),
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: ChatComposer(
          inputKey: inputKey,
          controller: input,
          focus: focus,
          undo: undo,
          richText: true,
          flush: flush,
          onExpand: () {},
          onCollapse: null,
          contextBar: contextBar,
          files: files,
          sending: sending,
          onAttach: onAttach,
          onStart: onStart,
          onStop: onStop,
          stopLabel: s.chatStop,
          onSend: onSend,
          onUnattach: onUnattach,
        ),
      ),
    ),
  );

  final bar = find.byWidgetPredicate(
    (w) => w is SurfaceBox && w.surface == Surface.messageBar,
  );

  for (final native in [true, false]) {
    testWidgets(
      'Gallery and albums keep the draft above the ${native ? "Android" : "Flutter"} keyboard',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(384, 832);
        addTearDown(tester.view.reset);
        addTearDown(KeyboardGap.instance.forget);
        const channel = MethodChannel('caldo/attachments');
        final messenger = tester.binding.defaultBinaryMessenger;
        final requests = <bool>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'galleryPage':
              return {
                'access': 'full',
                'photos': [
                  {'id': '1', 'name': '1.jpg'},
                ],
                'more': false,
              };
            case 'cameraAccess':
              requests.add(call.arguments['request'] as bool);
              return false;
            case 'galleryAlbums':
              return [
                for (var i = 0; i < 50; i++)
                  {
                    'name': 'Folder $i',
                    'count': 12,
                    'bucket': '$i',
                    'cover': '$i',
                  },
              ];
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await tester.pumpWidget(
          host(
            onSend: () {},
            onAttach: () =>
                showChatAttachmentPicker(tester.element(find.byKey(inputKey))),
          ),
        );
        await tester.enterText(find.byKey(inputKey), 'Draft');
        if (native) {
          KeyboardGap.instance.covered.value = 352;
        } else {
          tester.view.viewInsets = const FakeViewPadding(bottom: 352);
        }
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip(s.chatAttachFiles));
        await tester.pumpAndSettle();
        expect(focus.hasPrimaryFocus, isTrue);
        expect(requests, [false]);
        expect(
          tester.getBottomLeft(find.text(s.attachFile)).dy,
          inInclusiveRange(440, 480),
        );
        expect(find.text(s.attachmentGallery), findsNothing);
        await tester.drag(
          find.byKey(chatGalleryHeaderKey),
          const Offset(0, -100),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(s.attachmentGallery));
        await tester.pumpAndSettle();
        final albums = find.byType(ListView);
        expect(tester.getBottomLeft(albums).dy, lessThanOrEqualTo(480));
        expect(find.text('Folder 49'), findsNothing);
        await tester.drag(albums, const Offset(0, -250));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Folder 6'));
        await tester.pumpAndSettle();
        expect(find.text('Folder 6'), findsOne);
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(find.text('Folder 6'), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(focus.hasPrimaryFocus, isTrue);
        expect(tester.testTextInput.isVisible, isTrue);
        expect(input.text, 'Draft');
      },
    );
  }

  testWidgets('phone bar keeps full tap targets and grows with the draft', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(384, 832);
    addTearDown(tester.view.reset);
    var attached = 0;
    var sent = 0;
    await tester.pumpWidget(
      host(onAttach: () => attached++, onSend: () => sent++),
    );
    final field = find.byKey(inputKey);
    final send = find.byTooltip(s.chatSendNow);
    final attach = find.byTooltip(s.chatAttachFiles);
    final circle = find.byWidgetPredicate(
      (w) => w is SurfaceBox && w.surface == Surface.sendButton,
    );
    final rest = tester.getRect(bar);
    expect(rest.height, 44);
    final hint = find.text(s.chatMessage);
    expect(tester.getCenter(hint).dy, rest.center.dy);
    expect(tester.getSize(circle), const Size.square(38));
    for (final target in [attach, send]) {
      expect(tester.getSize(target), const Size.square(48));
      expect(tester.getCenter(target).dy, rest.center.dy);
    }
    await tester.tapAt(tester.getCenter(attach) + const Offset(0, -22));
    expect(attached, 1);
    await tester.enterText(field, 'Message');
    await tester.pumpAndSettle();
    expect(tester.getRect(bar), rest);
    expect(tester.getCenter(find.byType(EditableText)).dy, rest.center.dy);
    await tester.tapAt(tester.getCenter(send) + const Offset(0, 22));
    expect(sent, 1);

    await tester.enterText(field, '');
    await tester.pumpAndSettle();
    expect(tester.getCenter(hint).dy, rest.center.dy);

    await tester.enterText(field, 'First\nSecond\nThird');
    await tester.pump();
    expect(tester.getRect(bar).top, lessThan(rest.top));
    expect(tester.getRect(bar).bottom, rest.bottom);
    expect(tester.getCenter(circle).dy, rest.center.dy);
    expect(find.byTooltip(s.chatExpandComposer), findsOneWidget);

    await tester.enterText(field, 'Message');
    tester.platformDispatcher.textScaleFactorTestValue = 1.7;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.getSize(bar).height, greaterThan(rest.height));
    expect(tester.getRect(bar).bottom, rest.bottom);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the floating bar blurs only when set in Surfaces', (
    tester,
  ) async {
    final previous = Look.current;
    addTearDown(() => Look.current = previous);
    final filters = find.descendant(
      of: bar,
      matching: find.byType(BackdropFilter),
    );
    Future<void> show(Look look) async {
      Look.current = Look.fromStorage(look.toStorage());
      await tester.pumpWidget(host(onSend: () {}));
    }

    await show(Look.defaults);
    expect(filters, findsNothing);
    final tinted = Look.defaults.withColour(
      Surface.messageBar,
      Brightness.dark,
      const Color(0x80542871),
    );
    await show(tinted);
    expect(filters, findsNothing);
    final blurred = tinted.withEffects(Surface.messageBar, [
      Effect(EffectKind.blur, const {'radius': 8.0}),
    ]);
    await show(blurred);
    expect(filters, findsOneWidget);
    await show(blurred.withEffects(Surface.messageBar, const []));
    expect(filters, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Linux Enter submits without interrupting multiline input or IME',
    (tester) async {
      final sent = <String>[];
      void send() => sent.add(input.text);

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(780, 560);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(host(onSend: send, flush: true));
      expect(find.byType(ChatSendGlyph), findsOneWidget);
      await tester.enterText(find.byKey(inputKey), 'First line');
      expect(await tester.sendKeyDownEvent(LogicalKeyboardKey.enter), isTrue);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      expect(sent, ['First line']);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      expect(await tester.sendKeyDownEvent(LogicalKeyboardKey.enter), isFalse);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      // The platform inserts the newline when the modifier leaves Enter to it.
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'First line\nSecond line',
          selection: TextSelection.collapsed(offset: 22),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
      expect(sent, ['First line', 'First line\nSecond line']);

      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: ' composing',
          selection: TextSelection.collapsed(offset: 10),
          composing: TextRange(start: 1, end: 10),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(sent, hasLength(2));
      expect(input.value.composing, const TextRange(start: 1, end: 10));
      await tester.pumpWidget(host(onSend: send, sending: true, flush: true));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(sent, hasLength(2));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'mobile Enter leaves the composer draft alone',
    (tester) async {
      var sends = 0;
      await tester.pumpWidget(host(onSend: () => sends++));
      await tester.enterText(find.byKey(inputKey), 'Draft');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(sends, 0);
      expect(input.text, 'Draft');
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Android tablets use the accent plane and phone layouts keep the arrow',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(600, 960);
      addTearDown(tester.view.reset);
      var sends = 0;
      final accent = AppAccent.presets[1];
      await tester.pumpWidget(host(accent: accent, onSend: () => sends++));

      final plane = find.byType(ChatSendGlyph);
      final send = find.byTooltip(s.chatSendNow);
      final planeContext = tester.element(plane);
      final theme = Theme.of(planeContext);
      expect(tester.getSize(send), const Size.square(48));
      expect(IconTheme.of(planeContext).color, AppTheme.of(planeContext).muted);

      await tester.enterText(find.byKey(inputKey), 'Tablet draft');
      await tester.pumpAndSettle();
      expect(IconTheme.of(planeContext).color, accent.color);
      final buttonMaterial = find.ancestor(
        of: send,
        matching: find.byWidgetPredicate(
          (widget) => widget is Material && widget.shape is CircleBorder,
        ),
      );
      expect(tester.widget<Material>(buttonMaterial).color, Colors.transparent);
      await tester.tap(send);
      expect(sends, 1);

      tester.view.physicalSize = const Size(960, 600);
      await tester.pumpAndSettle();
      expect(plane, findsOneWidget);

      tester.view.physicalSize = const Size(960, 599);
      await tester.pumpAndSettle();
      expect(plane, findsNothing);
      final arrow = tester.element(find.byIcon(Icons.arrow_upward_rounded));
      expect(IconTheme.of(arrow).color, theme.colorScheme.onPrimary);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('a held composer can start, stop, and send a draft', (
    tester,
  ) async {
    var starts = 0;
    var stops = 0;
    var sends = 0;
    await tester.pumpWidget(
      host(onStart: () => starts++, onSend: () => sends++),
    );

    await tester.tap(find.byTooltip(s.chatStartNow));
    expect(starts, 1);
    expect(sends, 0);

    await tester.pumpWidget(host(onStop: () => stops++, onSend: () => sends++));
    expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
    expect(find.byIcon(Icons.schedule_rounded), findsNothing);
    await tester.tap(find.byTooltip(s.chatStop));
    expect(stops, 1);

    await tester.enterText(find.byKey(inputKey), 'Keep this draft');
    await tester.pump();
    expect(find.byIcon(Icons.stop_rounded), findsNothing);
    await tester.tap(find.byTooltip(s.chatSendNow));
    expect(starts, 1);
    expect(sends, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reply and attachment controls keep the draft and its focus', (
    tester,
  ) async {
    const file = Attachment(
      file: 'stage/notes.txt',
      name: 'notes.txt',
      mime: 'text/plain',
      size: 12,
    );
    var cancellations = 0;
    final removed = <Attachment>[];
    Widget composer({bool sending = false}) => host(
      contextBar: ChatMessageContextBar(
        text: 'Previous message\nSecond line',
        label: s.chatReply,
        icon: Icons.reply_rounded,
        onCancel: sending ? null : () => cancellations++,
      ),
      files: const [file],
      sending: sending,
      onSend: () {},
      onUnattach: removed.add,
    );

    await tester.pumpWidget(composer());
    await tester.enterText(find.byKey(inputKey), 'My reply');
    await tester.pump();
    expect(find.text('Previous message'), findsOneWidget);
    expect(find.text('Second line'), findsNothing);
    await tester.tap(find.byTooltip('Cancel'));
    await tester.tap(find.byTooltip(s.delete));

    expect(cancellations, 1);
    expect(removed, [file]);
    expect(input.text, 'My reply');
    expect(focus.hasFocus, isTrue);

    await tester.pumpWidget(composer(sending: true));
    expect(find.text('notes.txt'), findsNothing);
    expect(find.byIcon(Icons.stop_rounded), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byTooltip(s.delete), findsNothing);
    final cancelButton = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == 'Cancel',
    );
    expect(tester.widget<IconButton>(cancelButton).onPressed, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
