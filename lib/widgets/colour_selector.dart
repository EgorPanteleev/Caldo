import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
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

  final ValueChanged<String?> onChanged;

  const ColourSelector({
    super.key,
    required this.value,
    this.groupColour,
    required this.onChanged,
  });

  static const _perRow = 8;
  static const _gap = 8.0;

  Future<void> _custom(BuildContext context) async {
    final made = await showCustomColourSheet(
      context,
      start: value == null ? groupColour : ListStyle.byId(value).color,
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

  const _Swatch({
    required this.size,
    required this.color,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Semantics(
      button: true,
      selected: selected,
      label: ListStyle.idOf(color),
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? p.text : p.border,
              width: selected ? 2 : 1,
            ),
          ),
          child: icon == null && !selected
              ? null
              : Icon(
                  icon ?? Icons.check,
                  size: size / 2,
                  color: _markOn(color),
                ),
        ),
      ),
    );
  }

  // Use the higher contrast mark on a solid swatch.
  static Color _markOn(Color color) =>
      color.computeLuminance() > 0.179 ? Colors.black : Colors.white;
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
            borderRadius: BorderRadius.circular(8),
            gradient: SweepGradient(colors: _wheel(0.6, 0.85)),
          ),
          child: Container(
            decoration: BoxDecoration(
              color: p.bg,
              borderRadius: BorderRadius.circular(6),
            ),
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

/// The shade field on the custom sheet.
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
}) async {
  final settings = context.read<SettingsProvider?>();
  final made = await showAppSheet<String>(
    context,
    avoidKeyboard: true,
    child: _CustomSheet(start: start),
  );
  if (made != null) await settings?.rememberColour(made);
  return made;
}

class _CustomSheet extends StatefulWidget {
  final Color? start;

  const _CustomSheet({this.start});

  @override
  State<_CustomSheet> createState() => _CustomSheetState();
}

class _CustomSheetState extends State<_CustomSheet> {
  // Violet, the app's own colour, when there is nothing to start from.
  HSVColor _hsv = HSVColor.fromColor(ListStyle.byId('violet').color);
  _ColourFormat _format = _ColourFormat.hex;
  late final TextEditingController _code;
  bool _valid = true;
  bool _copied = false;

  Color get _picked => _hsv.toColor();

  @override
  void initState() {
    super.initState();
    final start = widget.start;
    if (start != null) _hsv = _keepingHue(start);
    _code = TextEditingController(text: _format.encode(_picked));
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  /// [colour] as the square and strip show it. A grey has no hue of its
  /// own, so it keeps the one there is rather than sending the strip to red.
  HSVColor _keepingHue(Color colour) {
    final hsv = HSVColor.fromColor(colour.withValues(alpha: 1));
    return hsv.saturation == 0 ? hsv.withHue(_hsv.hue) : hsv;
  }

  void _updateCode() {
    final text = _format.encode(_picked);
    _code.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _valid = true;
    _copied = false;
  }

  void _pick(HSVColor hsv) => setState(() {
    _hsv = hsv;
    _updateCode();
  });

  void _type(String text) {
    final colour = _format.decode(text);
    setState(() {
      _valid = colour != null;
      _copied = false;
      if (colour != null) _hsv = _keepingHue(colour);
    });
  }

  Future<void> _copy() async {
    final format = _format;
    final text = format.encode(_picked);
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted &&
        _valid &&
        _format == format &&
        format.encode(_picked) == text) {
      setState(() => _copied = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final picked = _picked;
    final recent = context.select<SettingsProvider?, List<String>>(
      (s) => s?.customColours ?? const [],
    );
    void pick(Color c) => _pick(_keepingHue(c));
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Text(
                s.customColour,
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              SegmentedButton<_ColourFormat>(
                showSelectedIcon: false,
                style: SegmentedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  minimumSize: const Size(0, 32),
                  selectedForegroundColor: p.text,
                  selectedBackgroundColor: p.field,
                  foregroundColor: p.muted,
                  side: BorderSide(color: p.border),
                ),
                segments: const [
                  ButtonSegment(value: _ColourFormat.hex, label: Text('HEX')),
                  ButtonSegment(value: _ColourFormat.rgb, label: Text('RGB')),
                ],
                selected: {_format},
                onSelectionChanged: (selection) => setState(() {
                  _format = selection.single;
                  _updateCode();
                }),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                key: const Key('colour-preview'),
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: picked,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: p.border),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _code,
                  onChanged: _type,
                  autocorrect: false,
                  enableSuggestions: false,
                  textDirection: TextDirection.ltr,
                  textCapitalization: TextCapitalization.characters,
                  style: const TextStyle(
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: _format.hint,
                    errorText: _valid || _code.text.isEmpty
                        ? null
                        : _format.hint,
                    suffixIcon: IconButton(
                      icon: Icon(
                        _copied ? Icons.check : Icons.content_copy,
                        size: 19,
                      ),
                      tooltip: _copied
                          ? s.chatCopied
                          : MaterialLocalizations.of(context).copyButtonLabel,
                      onPressed: _valid ? _copy : null,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _ShadeSquare(
            hsv: _hsv,
            onChanged: (sat, value) =>
                _pick(_hsv.withSaturation(sat).withValue(value)),
          ),
          const SizedBox(height: 10),
          _HueStrip(
            hue: _hsv.hue,
            onChanged: (h) {
              // A hue asked for on a grey is a colour asked for: give it
              // some, or the strip would seem to do nothing.
              var hsv = _hsv.withHue(h);
              if (hsv.saturation == 0 || hsv.value == 0) {
                hsv = hsv
                    .withSaturation(0.6)
                    .withValue(hsv.value < 0.3 ? 0.85 : hsv.value);
              }
              _pick(hsv);
            },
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
                onTap: _valid
                    ? () => Navigator.of(context).pop(ListStyle.idOf(picked))
                    : null,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

enum _ColourFormat {
  hex('#RRGGBB'),
  rgb('rgb(0–255, 0–255, 0–255)');

  const _ColourFormat(this.hint);
  final String hint;

  static final _hex = RegExp(r'^#?([a-f0-9]{6})$', caseSensitive: false);
  static final _rgb = RegExp(r'^(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})$');
  static final _cssRgb = RegExp(r'^rgb\(\s*(.*?)\s*\)$', caseSensitive: false);

  String encode(Color colour) {
    if (this == hex) return ListStyle.idOf(colour);
    final argb = colour.toARGB32();
    return 'rgb(${(argb >> 16) & 255}, ${(argb >> 8) & 255}, ${argb & 255})';
  }

  Color? decode(String input) {
    final text = input.trim();
    if (this == hex) {
      final match = _hex.firstMatch(text);
      return match == null
          ? null
          : Color(0xFF000000 | int.parse(match[1]!, radix: 16));
    }
    final match = _rgb.firstMatch(_cssRgb.firstMatch(text)?[1] ?? text);
    if (match == null) return null;
    final r = int.parse(match[1]!);
    final g = int.parse(match[2]!);
    final b = int.parse(match[3]!);
    if (r > 255 || g > 255 || b > 255) return null;
    return Color.fromARGB(255, r, g, b);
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
                onTap: () => onTap(c),
              ),
          ],
        );
      },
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
  static const _thumb = 22.0;
  static const _edge = _thumb / 2;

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
                          stops: [_edge / width, 1 - _edge / width],
                        ),
                      ),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          gradient: const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Color(0x00000000), Color(0xFF000000)],
                            stops: [_edge / _height, 1 - _edge / _height],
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
      border: Border.all(color: Colors.white, width: 2),
      boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 4)],
    ),
  );
}

/// The wheel laid out flat, with a ring on the hue. Takes a tap or a
/// sideways drag; the sheet keeps the vertical one.
class _HueStrip extends StatelessWidget {
  final double hue;
  final ValueChanged<double> onChanged;

  const _HueStrip({required this.hue, required this.onChanged});

  static const _height = 12.0;
  static const _thumb = 22.0;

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
            height: 36,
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
