import 'package:caldo/widgets/terminal_lines.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

void main() {
  testWidgets(
    'scrollback follows scrolling, output and clearing the terminal',
    (tester) async {
      final terminal = Terminal();
      final controller = TerminalController();
      final scroll = ScrollController();
      final focus = FocusNode();
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 300,
              height: 180,
              child: RepaintBoundary(
                key: key,
                child: TerminalLines(
                  view: TerminalView(
                    terminal,
                    controller: controller,
                    focusNode: focus,
                    scrollController: scroll,
                    readOnly: true,
                    backgroundOpacity: 0,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      String lines(String colour) => List.filled(
        90,
        '\x1b[${colour}m                  \x1b[0m\r\n',
      ).join();
      Future<Color> firstLine() async {
        await tester.pump();
        final box =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        return (await tester.runAsync(() async {
          final img = await box.toImage();
          final data = (await img.toByteData())!;
          final index = (img.width * 5 + 10) * 4;
          img.dispose();
          return Color.fromARGB(
            255,
            data.getUint8(index),
            data.getUint8(index + 1),
            data.getUint8(index + 2),
          );
        }))!;
      }

      terminal.write(lines('41') + lines('42'));
      await tester.pump();
      scroll.jumpTo(0);
      final red = await firstLine();
      expect(red.r, greaterThan(red.g));
      scroll.jumpTo(scroll.position.maxScrollExtent * 0.8);
      final green = await firstLine();
      expect(green.g, greaterThan(green.r));
      scroll.jumpTo(0);
      expect(await firstLine(), red);
      terminal.write('\x1b[3J\x1b[2J\x1b[H${lines('44')}');
      await tester.pump();
      scroll.jumpTo(0);
      final blue = await firstLine();
      expect(blue.b, greaterThan(blue.r));
      await tester.pumpWidget(const SizedBox());
      scroll.dispose();
      controller.dispose();
      focus.dispose();
    },
  );
}
