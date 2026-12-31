import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import 'desk.dart';
import 'surface_box.dart';
import '../providers/settings_provider.dart';
import 'task_views.dart';

/// Identifies a screen header's title text.
const screenTitleKey = Key('screen-title');

/// The header every screen opens with: a back arrow on a pushed screen, a
/// title — on the three task views, the names of all three, this one lit
/// ([ViewTitles]) — an optional count pill, and trailing actions.
class ScreenHeader extends StatelessWidget {
  final String title;
  final int? count;
  final bool showBack;
  final bool centerTitle;

  /// Opens app navigation on a wide screen. Task views include it by default.
  final bool menu;
  final List<Widget> actions;

  /// Which of the task views this is, if it is one.
  final AppScreen? view;

  const ScreenHeader({
    super.key,
    required this.title,
    this.count,
    this.showBack = false,
    this.centerTitle = false,
    this.menu = false,
    this.actions = const [],
    this.view,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final views = view == null || showBack ? null : TaskViews.of(context);
    final button = !showBack && (menu || view != null)
        ? DeskMenu.buttonOf(context)
        : null;
    if (centerTitle &&
        button == null &&
        !showBack &&
        actions.isEmpty &&
        count == null &&
        view == null) {
      return Center(
        heightFactor: 1,
        child: Text(
          title,
          key: screenTitleKey,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleLarge?.copyWith(
            fontSize: 18,
            fontWeight: FontWeight.w500,
          ),
        ),
      );
    }
    final start = button == null ? 20.0 : DeskMenu.inset;
    return Padding(
      padding: EdgeInsets.fromLTRB(showBack ? 4 : start, 12, 12, 8),
      // In a desktop's wide window every screen's title stands at one
      // height, whether or not there is a button beside it to make the row
      // that tall: the sidebar swaps one for the next where it stands, and
      // a title seven points higher on Done than on Schedule jumped.
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: Desk.wideOf(context) ? 48 : 0),
        child: Row(
          children: [
            if (showBack)
              IconButton(
                icon: Icon(Icons.arrow_back, color: p.muted),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            if (button != null) ...[button, const SizedBox(width: 8)],
            // The title and its count pill take every pixel the actions leave;
            // a Spacer here would instead split that width with the title and
            // clip long names.
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: views != null && views.shown.length > 1
                        ? ViewTitles(
                            view: view!,
                            shown: views.shown,
                            onSelected: views.onSelected,
                            titleKey: screenTitleKey,
                          )
                        : Text(
                            title,
                            key: screenTitleKey,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                  ),
                  if (count != null) ...[
                    const SizedBox(width: 8),
                    SurfaceBox(
                      surface: Surface.pills,
                      radius: BorderRadius.circular(20),
                      rim: BorderSide(color: p.border),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        child: Text(
                          '$count',
                          style: TextStyle(
                            color: p.muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}

/// Small uppercase section label in the Obsidian style.
class SectionLabel extends StatelessWidget {
  final String text;
  final Color? color;
  const SectionLabel(this.text, {super.key, this.color});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        text,
        style: TextStyle(
          color: color ?? AppTheme.of(context).faint,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.2,
        ),
      ),
    );
  }
}

/// A centred placeholder for an empty list, in the muted Obsidian style.
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;

  /// Whether a placeholder taller than its space scrolls, or is shrunk to fit.
  /// Where the space around it takes drags of its own — the calendar's day
  /// panel, which opens and closes the month — a scroll view in the middle of
  /// it would take them instead.
  final bool scrolls;
  final Widget? action;

  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.scrolls = true,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 52, color: p.faint),
        const SizedBox(height: 14),
        Text(
          title,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: p.muted,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(color: p.faint, fontSize: 13, height: 1.4),
        ),
        if (action != null) ...[const SizedBox(height: 16), action!],
      ],
    );
    // Scrollable, or shrunk, so it still fits when the space left under a
    // calendar grid or a header is shorter than the placeholder itself.
    return Center(
      child: scrolls
          ? SingleChildScrollView(
              padding: const EdgeInsets.all(32),
              child: content,
            )
          : FittedBox(
              fit: BoxFit.scaleDown,
              child: Padding(padding: const EdgeInsets.all(32), child: content),
            ),
    );
  }
}

/// The date a run of entries belongs to, on Schedule and in the Done log. Written out plainly — it is a date,
/// not a section, and the uppercase label with a count beside it made a
/// heading out of something the eye should pass straight over.
///
/// A day the reader has a word for — today, tomorrow, yesterday — wears it on
/// a badge, with the date itself written beside it. The word alone replaced
/// the date, so the one day most likely to be looked up was the one day not
/// written down.
class DayHeader extends StatelessWidget {
  final String? word;
  final String? label;
  final Color? color;

  const DayHeader({super.key, this.word, this.label, this.color})
    : assert(word != null || label != null);

  /// The room above the heading.
  static const above = 24.0;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final style = TextStyle(
      color: color ?? p.text,
      fontSize: 14.5,
      fontWeight: FontWeight.w600,
    );
    final badge = word == null
        ? null
        : Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 5),
            child: Text(
              word!,
              style: style.copyWith(
                color: color == null ? p.bg : Colors.white,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                height: 1,
              ),
            ),
          );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, above, 20, 10),
      child: Row(
        children: [
          if (word != null)
            // Today's is a pill; Overdue's red is a signal's, and stays.
            color == null
                ? SurfaceBox(
                    surface: Surface.pills,
                    colour: p.text,
                    radius: BorderRadius.circular(9),
                    child: badge!,
                  )
                : DecoratedBox(
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: badge!,
                  ),
          if (word != null && label != null) const SizedBox(width: 10),
          // The date gives way before the word does: in some languages the
          // pair is longer than a narrow phone, and the word is the part
          // read first.
          if (label != null)
            Flexible(
              child: Text(
                label!,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.fade,
                style: style,
              ),
            ),
        ],
      ),
    );
  }
}

/// Back to today, drawn as today's date on a page — the same thing a desk
/// calendar's torn-off sheet says, and it names the day it will take you to.
/// Schedule and the calendar both carry it.
class TodayButton extends StatelessWidget {
  final VoidCallback onTap;

  const TodayButton({super.key, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Tooltip(
      message: S.of(context).today,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(9),
          child: Padding(
            padding: const EdgeInsets.all(7),
            // A page outlined and clear, as built: the pills' colour
            // fills it once one is set.
            child: SurfaceBox(
              surface: Surface.pills,
              colour: Colors.transparent,
              radius: BorderRadius.circular(7),
              rim: BorderSide(color: p.muted, width: 1.6),
              child: Container(
                width: 27,
                height: 27,
                alignment: Alignment.center,
                child: Text(
                  '${DateTime.now().day}',
                  style: TextStyle(
                    color: p.text,
                    fontSize: 13,
                    height: 1,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
