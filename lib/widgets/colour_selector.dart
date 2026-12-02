import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../models/task_list.dart';
import '../providers/settings_provider.dart';
import '../theme/app_theme.dart';
import 'date_time_pickers.dart';

/// The swatches a task or a group picks its colour from: the palette in two
/// rows of eight, round the wheel, and under them the group's own colour
/// (for a task, marked with a link rather than a colour of its own), the
/// colours last made on the custom sheet, and a plus that opens it.
class ColourSelector extends StatelessWidget {
  final String? value;

  /// The colour of the task's group, offered first on the last row as "no
  /// colour of its own" (a null [value]). Null for a group, which has no
  /// group to fall back on.
  final Color? groupColour;

  /// What the custom sheet's sample card says: the task's title, or the
  /// group's name.
  final String sample;
  final ValueChanged<String?> onChanged;

  const ColourSelector({
    super.key,
    required this.value,
    this.groupColour,
    required this.sample,
    required this.onChanged,
  });

  static const _perRow = 8;
  static const _gap = 10.0;

  Future<void> _custom(BuildContext context) async {
    final made = await showCustomColourSheet(
      context,
      start: value == null ? groupColour : ListStyle.byId(value).color,
      sample: sample,
    );
    if (made != null) onChanged(made);
  }

  @override
  Widget build(BuildContext context) {
    final recent = context.select<SettingsProvider?, List<String>>(
      (s) => s?.customColours ?? const [],
    );
    // A colour of the task's own that has fallen off the recent ones, or
    // came in a backup, is still shown, picked, where they are.
    final own = ListStyle.isCustom(value) && !recent.contains(value)
        ? value
        : null;
    final room =
        _perRow - 1 - (groupColour == null ? 0 : 1) - (own == null ? 0 : 1);
    return LayoutBuilder(
      builder: (context, constraints) {
        // Eight to a row on any phone, so the palette's two rows are the
        // wheel's two halves.
        final size = ((constraints.maxWidth - _gap * (_perRow - 1)) / _perRow)
            .floorToDouble()
            .clamp(24.0, 36.0);
        Widget swatch(String? id, Color color, {IconData? icon}) => _Swatch(
          size: size,
          color: color,
          selected: value == id,
          icon: icon,
          onTap: () => onChanged(id),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: _gap,
              runSpacing: _gap,
              children: [
                for (final style in ListStyle.presets)
                  swatch(style.id, style.color),
              ],
            ),
            const SizedBox(height: _gap),
            Wrap(
              spacing: _gap,
              runSpacing: _gap,
              children: [
                if (groupColour != null)
                  swatch(null, groupColour!, icon: Icons.link),
                if (own != null) swatch(own, ListStyle.byId(own).color),
                for (final id in recent.take(room))
                  swatch(id, ListStyle.byId(id).color),
                _MakeSwatch(
                  key: customColourKey,
                  size: size,
                  onTap: () => _custom(context),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _Swatch extends StatelessWidget {
  final double size;
  final Color color;
  final bool selected;
  final IconData? icon;
  final VoidCallback onTap;

  /// Whether it is drawn faint until picked. The palette's are, so the one
  /// picked stands out of it; the custom sheet's tones are not, since
  /// telling them apart is all they are there for.
  final bool fades;

  const _Swatch({
    required this.size,
    required this.color,
    required this.selected,
    required this.onTap,
    this.icon,
    this.fades = true,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color.withValues(alpha: selected || !fades ? 1 : 0.35),
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? p.text : p.border,
            width: selected ? 2 : 1,
          ),
        ),
        child: icon != null
            ? Icon(icon, size: size * 0.47, color: ListStyle.markOn(color))
            : (selected
                  ? Icon(
                      Icons.check,
                      size: size / 2,
                      color: ListStyle.markOn(color),
                    )
                  : null),
      ),
    );
  }
}

/// The plus that opens the custom sheet: ringed with the whole wheel, the
/// one swatch that is every colour rather than one.
class _MakeSwatch extends StatelessWidget {
  final double size;
  final VoidCallback onTap;

  const _MakeSwatch({super.key, required this.size, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Tooltip(
      message: S.of(context).customColour,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          width: size,
          height: size,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: SweepGradient(colors: _wheel(0.6, 0.85)),
          ),
          child: Container(
            decoration: BoxDecoration(color: p.bg, shape: BoxShape.circle),
            child: Icon(Icons.add, size: size / 2, color: p.text),
          ),
        ),
      ),
    );
  }
}

/// The plus on [ColourSelector].
const customColourKey = Key('custom-colour');

/// The hue strip on the custom sheet.
const hueStripKey = Key('hue-strip');

/// The square of shades under the sample on the custom sheet.
const shadeSquareKey = Key('shade-square');

/// The greys on the custom sheet, black to white, eight to a row like the
/// palette's.
final _greys = [
  for (var i = 0; i < 8; i++)
    Color.fromARGB(255, i * 255 ~/ 7, i * 255 ~/ 7, i * 255 ~/ 7),
];

/// The wheel red to red at a saturation and brightness.
List<Color> _wheel(double s, double v) => [
  for (var h = 0; h <= 360; h += 30)
    HSVColor.fromAHSV(1, h.toDouble(), s, v).toColor(),
];

/// Opens the custom sheet at [start]. Returns the colour made, as it is
/// stored, or null if none was; one made is put first among the recent
/// ones, wherever the sheet was opened from.
Future<String?> showCustomColourSheet(
  BuildContext context, {
  Color? start,
  required String sample,
}) async {
  final settings = context.read<SettingsProvider?>();
  final made = await showAppSheet<String>(
    context,
    child: _CustomSheet(start: start, sample: sample),
  );
  if (made != null) await settings?.rememberColour(made);
  return made;
}

class _CustomSheet extends StatefulWidget {
  final Color? start;
  final String sample;

  const _CustomSheet({this.start, required this.sample});

  @override
  State<_CustomSheet> createState() => _CustomSheetState();
}

class _CustomSheetState extends State<_CustomSheet> {
  // Violet, the app's own colour, when there is nothing to start from.
  HSVColor _hsv = HSVColor.fromColor(ListStyle.byId('violet').color);

  @override
  void initState() {
    super.initState();
    final start = widget.start;
    if (start != null) _hsv = _keepingHue(start);
  }

  /// [colour] as the square and strip show it. A grey has no hue of its
  /// own, so it keeps the one there is rather than sending the strip to red.
  HSVColor _keepingHue(Color colour) {
    final hsv = HSVColor.fromColor(colour.withValues(alpha: 1));
    return hsv.saturation == 0 ? hsv.withHue(_hsv.hue) : hsv;
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final picked = _hsv.toColor();
    final recent = context.select<SettingsProvider?, List<String>>(
      (s) => s?.customColours ?? const [],
    );
    void pick(Color c) => setState(() => _hsv = _keepingHue(c));
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            s.customColour,
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 14),
          _SampleCard(colour: picked, title: widget.sample),
          const SizedBox(height: 18),
          _ShadeSquare(
            hsv: _hsv,
            onChanged: (sat, value) => setState(
              () => _hsv = _hsv.withSaturation(sat).withValue(value),
            ),
          ),
          const SizedBox(height: 14),
          _HueStrip(
            hue: _hsv.hue,
            onChanged: (h) => setState(() {
              // A hue asked for on a grey is a colour asked for: give it
              // some, or the strip would seem to do nothing.
              _hsv = _hsv.withHue(h);
              if (_hsv.saturation < 0.05) {
                _hsv = _hsv
                    .withSaturation(0.6)
                    .withValue(_hsv.value < 0.3 ? 0.85 : _hsv.value);
              }
            }),
          ),
          const SizedBox(height: 16),
          _SwatchRow(colours: _greys, picked: picked, onTap: pick),
          if (recent.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              s.recentColours,
              style: TextStyle(
                color: AppTheme.of(context).muted,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 8),
            _SwatchRow(
              colours: [for (final id in recent) ListStyle.byId(id).color],
              picked: picked,
              onTap: pick,
            ),
          ],
          const SizedBox(height: 14),
          Row(
            // The same pair the pickers end with, drawn in towards the
            // middle rather than out to the corners.
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              SheetAction(
                label: s.cancel,
                onTap: () => Navigator.of(context).pop(),
              ),
              SheetAction(
                label: s.save,
                onTap: () => Navigator.of(context).pop(ListStyle.idOf(picked)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Colours to start from on the custom sheet, eight to a row as on
/// [ColourSelector], the one that is the colour made ticked.
class _SwatchRow extends StatelessWidget {
  final List<Color> colours;
  final Color picked;
  final ValueChanged<Color> onTap;

  const _SwatchRow({
    required this.colours,
    required this.picked,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const perRow = ColourSelector._perRow;
        const gap = ColourSelector._gap;
        final size = ((constraints.maxWidth - gap * (perRow - 1)) / perRow)
            .floorToDouble()
            .clamp(24.0, 36.0);
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final c in colours.take(perRow))
              _Swatch(
                size: size,
                color: c,
                selected: c.toARGB32() == picked.toARGB32(),
                fades: false,
                onTap: () => onTap(c),
              ),
          ],
        );
      },
    );
  }
}

/// The colour as a card wears it — a quarter of it over the ground, the
/// tick in it at full strength — since that is where it will be seen, and a
/// swatch at full strength says little about how the card will look. Its
/// hex at the end, for matching a colour from elsewhere.
class _SampleCard extends StatelessWidget {
  final Color colour;
  final String title;

  const _SampleCard({required this.colour, required this.title});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      decoration: BoxDecoration(
        color: colour.withValues(alpha: 0.24),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colour.withValues(alpha: 0.56), width: 1.5),
      ),
      child: Row(
        children: [
          Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: colour, width: 1.8),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: p.text,
                fontSize: 15,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            ListStyle.idOf(colour),
            style: TextStyle(
              color: p.muted,
              fontSize: 13,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// Saturation across and brightness down at the strip's hue: white in the
/// top left corner, the hue in the top right, black along the bottom and
/// the greys down the left edge. Claims the finger at once, so a drag down
/// it shades the colour rather than taking the sheet down.
class _ShadeSquare extends StatelessWidget {
  final HSVColor hsv;
  final void Function(double saturation, double value) onChanged;

  const _ShadeSquare({required this.hsv, required this.onChanged});

  static const _height = 150.0;
  static const _thumb = 26.0;
  static const _edge = 8.0;

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        // The last few points at each edge are the edge, so pure black,
        // white and the greys take no aim to the pixel.
        double along(double x, double run) =>
            ((x - _edge) / (run - 2 * _edge)).clamp(0.0, 1.0);
        void at(Offset o) =>
            onChanged(along(o.dx, width), 1 - along(o.dy, _height));
        return RawGestureDetector(
          key: shadeSquareKey,
          behavior: HitTestBehavior.opaque,
          gestures: {
            EagerGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
                  EagerGestureRecognizer.new,
                  (_) {},
                ),
          },
          child: Listener(
            // The corners too, rounded off as they are drawn.
            behavior: HitTestBehavior.opaque,
            onPointerDown: (e) => at(e.localPosition),
            onPointerMove: (e) => at(e.localPosition),
            child: SizedBox(
              height: _height,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: p.border),
                        gradient: LinearGradient(
                          colors: [
                            Colors.white,
                            HSVColor.fromAHSV(1, hsv.hue, 1, 1).toColor(),
                          ],
                        ),
                      ),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          gradient: const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Color(0x00000000), Color(0xFF000000)],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left:
                        _edge +
                        hsv.saturation * (width - 2 * _edge) -
                        _thumb / 2,
                    top:
                        _edge +
                        (1 - hsv.value) * (_height - 2 * _edge) -
                        _thumb / 2,
                    child: _Ring(size: _thumb, colour: hsv.toColor()),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The ring on the square and the strip: the colour under it, rimmed white.
class _Ring extends StatelessWidget {
  final double size;
  final Color colour;

  const _Ring({required this.size, required this.colour});

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: colour,
      shape: BoxShape.circle,
      border: Border.all(color: Colors.white, width: 3),
      boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 6)],
    ),
  );
}

/// The wheel laid out flat, with a ring on the hue. Takes a tap or a
/// sideways drag; the sheet keeps the vertical one.
class _HueStrip extends StatelessWidget {
  final double hue;
  final ValueChanged<double> onChanged;

  const _HueStrip({required this.hue, required this.onChanged});

  static const _height = 28.0;
  static const _thumb = 28.0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        // The ring's centre runs from half a ring in to half a ring short
        // of the end, so it never hangs off either side.
        final run = width - _thumb;
        void at(double x) =>
            onChanged(((x - _thumb / 2) / run).clamp(0.0, 1.0) * 360);
        return GestureDetector(
          key: hueStripKey,
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => at(d.localPosition.dx),
          onHorizontalDragStart: (d) => at(d.localPosition.dx),
          onHorizontalDragUpdate: (d) => at(d.localPosition.dx),
          child: SizedBox(
            height: _thumb + 4,
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                Container(
                  height: _height,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(_height / 2),
                    gradient: LinearGradient(
                      colors: _wheel(1, 1),
                      // The ends are under the ring's centre at 0 and 360,
                      // so the colour under the ring is the one picked.
                      stops: [
                        for (var i = 0; i <= 12; i++)
                          (_thumb / 2 + run * i / 12) / width,
                      ],
                    ),
                  ),
                ),
                Positioned(
                  left: run * hue.clamp(0, 360) / 360,
                  child: _Ring(
                    size: _thumb,
                    colour: HSVColor.fromAHSV(1, hue % 360, 1, 1).toColor(),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
