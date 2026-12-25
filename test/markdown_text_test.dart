import 'package:caldo/l10n/strings.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/widgets/markdown_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/text_runs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const browser = MethodChannel('caldo/updates');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> opened;
  late List<String> copied;
  late bool canOpen;

  setUp(() {
    opened = [];
    copied = [];
    canOpen = true;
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
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(browser, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> tapLink(WidgetTester tester, String markdown) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first),
        localizationsDelegates: const [S.delegate],
        home: Scaffold(body: SelectionArea(child: MarkdownText(markdown))),
      ),
    );
    final text = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.byType(MarkdownText),
        matching: find.byType(RichText),
      ),
    );
    expect(text.text.toPlainText(), 'Open');
    final box = text
        .getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 4),
        )
        .single;
    await tester.tapAt(text.localToGlobal(box.toRect().center));
    await tester.pump();
  }

  testWidgets('a Markdown link opens its full web address on tap', (
    tester,
  ) async {
    const url = 'https://example.com/wiki/Topic_(name)#details';
    await tapLink(tester, '[Open]($url)');
    expect(opened.single.method, 'open');
    expect(opened.single.arguments, {'url': url});
    expect(copied, isEmpty);
  });

  testWidgets('links survive a paragraph being evicted and rebuilt', (
    tester,
  ) async {
    const url = 'https://example.com/scroll';
    await tapLink(tester, '[Open]($url)');
    await tester.pumpWidget(const SizedBox.shrink());
    await tapLink(tester, '[Open]($url)');
    expect(opened.map((call) => call.arguments['url']), [url, url]);
  });

  testWidgets('a failed browser launch copies the address', (tester) async {
    canOpen = false;
    const url = 'https://example.com/';
    await tapLink(tester, '[Open]($url)');
    expect(opened.single.arguments, {'url': url});
    expect(copied, [url]);
    expect(find.text('Link copied'), findsOneWidget);
  });

  testWidgets('a worker file reference copies its path and line', (
    tester,
  ) async {
    const path = '/home/worker/My Project/app.dart:42';
    await tapLink(tester, '[Open](<$path>)');
    expect(opened, isEmpty);
    expect(copied, [path]);
    expect(find.text('Link copied'), findsOneWidget);
  });

  testWidgets('an unsupported scheme is displayed as plain text', (
    tester,
  ) async {
    await tapLink(tester, '[Open](caldo://invite/example)');
    final rendered = tester.widget<RichText>(
      find.descendant(
        of: find.byType(MarkdownText),
        matching: find.byType(RichText),
      ),
    );
    final inline = (rendered.text as TextSpan).children!.single as TextSpan;
    final label = inline.children!.single as TextSpan;
    expect(label.style?.decoration, isNull);
    expect(label.recognizer, isNull);
    expect(opened, isEmpty);
    expect(copied, isEmpty);
  });

  testWidgets('combines emphasis and keeps escaped marks and code literal', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(AppAccent.presets.first),
        home: const Scaffold(
          body: MarkdownText(r'***Both***, ~~gone~~, \*literal\*, ``a`b``'),
        ),
      ),
    );
    final paragraph = tester.widget<Text>(
      find.text('Both, gone, *literal*, a`b'),
    );
    final styles = Map.fromEntries(
      textRuns(paragraph.textSpan).map((run) => MapEntry(run.$1, run.$2)),
    );
    expect(styles['Both']!.fontWeight, FontWeight.w700);
    expect(styles['Both']!.fontStyle, FontStyle.italic);
    expect(styles['gone']!.decoration, TextDecoration.lineThrough);
    expect(styles['a`b']!.fontFamily, MarkdownText.mono);
    expect(MarkdownText.hasBlockFormatting('| a command prompt'), isFalse);
    expect(MarkdownText.hasBlockFormatting('| Name |\n| --- |\n| A |'), isTrue);
  });
}
