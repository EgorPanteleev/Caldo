import 'package:caldo/calendar/calendar_motion.dart';
import 'package:caldo/calendar/calendar_pages.dart';
import 'package:caldo/calendar/month_geometry.dart';
import 'package:caldo_worker/utils/days.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'a drag uses the range on its side of compact and stops one mode away',
    () {
      double drag(double value, double from, double delta) =>
          CalendarMotion.drag(
            value: value,
            from: from,
            delta: delta,
            rangeUp: 400,
            rangeDown: 200,
          );
      expect(drag(0, 0, 40), 0.1);
      expect(drag(0, 0, -40), -0.2);
      expect(drag(-0.2, -1, 200), 0);
      expect(drag(0.1, 1, -400), 0);
    },
  );

  test('release uses the fifth-of-a-mode threshold and respects the flick', () {
    ({double target, double velocity}) release(double value, double pixels) =>
        CalendarMotion.release(
          value: value,
          from: 0,
          pixelsPerSecond: pixels,
          rangeUp: 400,
          rangeDown: 200,
        );
    expect(release(0.2, 0).target, 0);
    expect(release(0.21, 0).target, 1);
    expect(release(-0.21, 0).target, -1);
    expect(release(0.05, 320), (target: 1.0, velocity: 0.8));
    expect(release(-0.05, -160), (target: -1.0, velocity: -0.8));
    expect(release(0.21, -320).target, -1);
  });

  test('tapping walks through the modes and reverses at the ends', () {
    var value = 0.0;
    var direction = 1;
    final targets = <double>[];
    for (var i = 0; i < 5; i++) {
      final tap = CalendarMotion.tap(value, direction);
      value = tap.target;
      direction = tap.direction;
      targets.add(value);
    }
    expect(targets, [1.0, 0.0, -1.0, 0.0, 1.0]);
  });

  test('a fast snap stays within the target and settles exactly at rest', () {
    for (final (from, to) in [(0.0, 1.0), (0.0, -1.0), (0.75, 1.0)]) {
      final glide = CalendarGlide(
        from: from,
        to: to,
        velocity: (to - from).sign * 60,
      );
      expect(
        glide.seconds,
        closeTo(0.46 * (0.5 + (to - from).abs() / 2), 1e-9),
      );
      expect(glide.positionAt(0), from);
      expect(glide.positionAt(glide.seconds), to);
      expect(glide.velocityAt(glide.seconds), 0);
      var last = from;
      for (var i = 1; i <= 20; i++) {
        final next = glide.positionAt(glide.seconds * i / 20);
        expect((next - last) * (to - from), greaterThanOrEqualTo(0));
        expect((to - next) * (to - from), greaterThanOrEqualTo(0));
        last = next;
      }
    }
  });

  test('the day pane retains its week layout height during the collapse', () {
    final heights = CalendarHeights(available: 600, handle: 24, rows: 5);
    expect(heights.gridAt(-1), heights.week);
    expect(heights.gridAt(0), heights.compact);
    expect(heights.gridAt(1), heights.opened);
    expect(heights.panelLayoutAt(-0.5), heights.panelLayoutAt(-1));
    expect(
      heights.panelHiddenAt(-0.5) + heights.panelVisibleAt(-0.5),
      closeTo(heights.panelLayoutAt(-1), 1e-9),
    );
    expect(CalendarViewMode.week.height(260, rows: 5), closeTo(62.4, 1e-9));
    expect(CalendarViewMode.compact.height(600, rows: 5), 280);
    expect(CalendarViewMode.expanded.height(600, rows: 5), 600);
  });

  for (final text in ['2011-12-30', '1994-12-31']) {
    test(
      'a skipped civil date stays distinct in paging and geometry ($text)',
      () {
        final day = CivilDate.tryParse(text)!.calendar;
        final previous = addDays(day, -1);
        final next = addDays(day, 1);
        final pages = CalendarPages(previous);
        for (final mondayFirst in [true, false]) {
          final month = pages.monthAt(pages.monthPageOf(day));
          final geometry = MonthGeometry(
            month: month,
            mondayFirst: mondayFirst,
            selected: day,
            weekCollapse: 1,
            width: 350,
            height: 72,
          );
          final cell = geometry.cellOrigin(day)!;
          expect(cell.top, closeTo(0, 1e-9));
          expect(
            geometry.dayAtPoint(cell.left + geometry.cellWidth / 2, 36),
            day,
          );
          expect(geometry.cellOrigin(previous), isNot(cell));
          expect(geometry.cellOrigin(next), isNot(cell));

          final week = pages.weekPageOf(day, mondayFirst: mondayFirst);
          expect(
            pages.weekDayAt(week, selected: day, mondayFirst: mondayFirst),
            day,
          );
          expect(
            pages.weekDayAt(week + 1, selected: day, mondayFirst: mondayFirst),
            addDays(day, 7),
          );
        }
        final current = pages.dayPageOf(previous, anchor: previous);
        final near = pages.dayPageOf(day, anchor: previous);
        expect(
          pages.daySlide(day, current: current, target: near).anchor,
          isNull,
        );
        expect(pages.dayAt(near, anchor: previous), day);
        expect(pages.dayAt(near + 1, anchor: previous), next);

        final farAnchor = addDays(day, -90);
        final far = pages.dayPageOf(day, anchor: farAnchor);
        final slide = pages.daySlide(day, current: current, target: far);
        expect(slide.page, current + 1);
        expect(pages.dayAt(slide.page, anchor: slide.anchor!), day);
      },
    );
  }
}
