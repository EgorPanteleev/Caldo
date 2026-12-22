import 'package:caldo/l10n/strings.dart';
import 'package:caldo/models/app_screen.dart';
import 'package:caldo/widgets/navigation_items.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('navigation labels follow saved screen indices in each language', () {
    for (final locale in S.supported) {
      final words = S.forCode(locale.languageCode);
      expect(screenItems.map((item) => item.label(words)), [
        for (final screen in AppScreen.values)
          switch (screen) {
            AppScreen.schedule => words.schedule,
            AppScreen.calendar => words.calendar,
            AppScreen.board => words.board,
            AppScreen.done => words.done,
            AppScreen.vault => words.vault,
            AppScreen.agents => words.agents,
          },
        words.settings,
      ]);
      expect(tasksItem.label(words), words.tasks);
    }
    expect(standaloneTabs, [
      AppScreen.calendar,
      AppScreen.vault,
      AppScreen.agents,
    ]);
  });
}
