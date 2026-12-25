import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../utils/dates.dart';
import 'gallery_header.dart';

/// The month of the first visible row and a grip for scrolling long albums.
class GalleryMonth extends StatelessWidget {
  const GalleryMonth({
    super.key,
    required this.scroll,
    required this.month,
    required this.expanded,
    required this.fill,
  });

  final ScrollController scroll;
  final ValueListenable<DateTime?> month;
  final ValueListenable<bool> expanded;
  final Color fill;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([month, expanded]),
    builder: (context, _) {
      final date = month.value;
      if (!expanded.value || date == null) return const SizedBox.shrink();
      final p = AppTheme.of(context);
      final pill = ShapeDecoration(
        color: galleryControlColour(context, fill),
        shape: StadiumBorder(side: BorderSide(color: p.border)),
      );
      final label = IgnorePointer(
        child: DecoratedBox(
          decoration: pill,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            child: Text(
              Dates.monthYear(date),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: p.text,
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      );
      return LayoutBuilder(
        builder: (context, box) {
          const top = 72.0;
          const diameter = 48.0;
          final travel = box.maxHeight - top - diameter - 8;
          if (travel <= 0) return const SizedBox.shrink();
          return ListenableBuilder(
            listenable: scroll,
            builder: (context, child) {
              if (!scroll.hasClients || !scroll.position.hasContentDimensions) {
                return const SizedBox.shrink();
              }
              final end = scroll.position.maxScrollExtent;
              if (end <= 0) return const SizedBox.shrink();
              return Stack(
                children: [
                  PositionedDirectional(
                    top: top + travel * (scroll.offset / end).clamp(0, 1),
                    end: -14,
                    start: 8,
                    child: child!,
                  ),
                ],
              );
            },
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Flexible(child: label),
                const SizedBox(width: 6),
                GestureDetector(
                  // Let taps through to the selection mark underneath.
                  behavior: HitTestBehavior.translucent,
                  onVerticalDragUpdate: (details) {
                    final end = scroll.position.maxScrollExtent;
                    scroll.jumpTo(
                      (scroll.offset + details.delta.dy * end / travel).clamp(
                        0,
                        end,
                      ),
                    );
                  },
                  child: IgnorePointer(
                    child: Container(
                      width: diameter,
                      height: diameter,
                      padding: const EdgeInsetsDirectional.only(end: 7),
                      decoration: pill,
                      child: Icon(Icons.unfold_more, size: 23, color: p.text),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      );
    },
  );
}
