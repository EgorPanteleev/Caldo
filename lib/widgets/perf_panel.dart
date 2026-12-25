part of 'perf_hud.dart';

/// Clamp after layout, including when a switch, the keyboard or a window
/// resize changes the room the panel needs.
class _Placement extends SingleChildLayoutDelegate {
  final Offset? at;

  const _Placement(this.at);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = math.max(0.0, size.width - childSize.width);
    final y = math.max(0.0, size.height - childSize.height);
    return Offset((at?.dx ?? 0).clamp(0, x), (at?.dy ?? y - 80).clamp(0, y));
  }

  @override
  bool shouldRelayout(_Placement oldDelegate) => oldDelegate.at != at;
}

class _Panel extends StatelessWidget {
  final _Reading? reading;
  final double hz;
  final bool numbers;
  final bool graphs;
  final bool collapsed;

  const _Panel({
    required this.reading,
    required this.hz,
    required this.numbers,
    required this.graphs,
    required this.collapsed,
  });

  static const _muted = Color(0xFFABB8CB);
  static const _mint = Color(0xFF5BE3BF);
  static const _blue = Color(0xFF82B7FF);
  static const _rule = Color(0x24FFFFFF);
  static const _strong = TextStyle(fontWeight: FontWeight.w600);
  static const _label = TextStyle(color: _muted);

  @override
  Widget build(BuildContext context) {
    final r = reading;
    final f = r?.frames;
    final budget = 1000 / hz;
    final recent = r?.recent ?? const <FrameTiming>[];

    Widget graph(Color colour, Duration Function(FrameTiming) time) => Padding(
      padding: const EdgeInsets.only(top: 5, bottom: 4),
      child: Row(
        children: [
          if (!graphs) const Text('Total  ', style: _label),
          Expanded(
            child: CustomPaint(
              size: const Size.fromHeight(32),
              painter: FrameGraph(
                samples: [
                  for (final t in recent) time(t).inMicroseconds / 1000,
                ],
                budget: budget,
                colour: colour,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text('${budget.toStringAsFixed(1)} ms', style: _label),
        ],
      ),
    );

    Widget timing(String name, Color colour, double? avg, double? peak) {
      Widget value(double? time) => Text(
        time == null || f?.count == 0 ? '—' : time.toStringAsFixed(1),
        style: _strong.copyWith(
          color: (time ?? 0) > budget ? FrameGraph.slow : null,
        ),
      );
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(
          children: [
            Text(name, style: _strong.copyWith(color: colour, fontSize: 12)),
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Row(
                  children: [
                    const Text('Avg  ', style: _label),
                    value(avg),
                    const Text('    Peak  ', style: _label),
                    value(peak),
                    const Text(' ms', style: _label),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      width: collapsed ? 108 : 264,
      decoration: BoxDecoration(
        color: const Color(0xFF151B26),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _rule),
        boxShadow: const [
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: DefaultTextStyle(
        style: const TextStyle(
          color: Color(0xFFF4F7FF),
          fontSize: 11,
          height: 1.2,
          fontFeatures: [FontFeature.tabularFigures()],
          decoration: TextDecoration.none,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _header(r),
            if (!collapsed) ...[
              const Divider(height: 12, thickness: 1, color: _rule),
              timing('UI', _mint, f?.buildAvg, f?.buildMax),
              if (graphs) graph(_mint, (t) => t.buildDuration),
              timing('Raster', _blue, f?.rasterAvg, f?.rasterMax),
              if (graphs)
                graph(_blue, (t) => t.rasterDuration)
              else
                graph(_muted, (t) => t.totalSpan),
              if (numbers) ...[
                const Divider(height: 14, thickness: 1, color: _rule),
                _resources(r),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _header(_Reading? r) {
    final slow = r?.frames.janky;
    return Row(
      children: [
        Expanded(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              children: [
                Text('${r?.fps ?? '—'}', style: _strong.copyWith(fontSize: 20)),
                Text(' FPS', style: _strong.copyWith(color: _mint)),
                if (!collapsed) Text('  ${hz.round()} Hz', style: _label),
              ],
            ),
          ),
        ),
        if (!collapsed)
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Row(
                children: [
                  Text(
                    '${slow ?? '—'} slow',
                    style: _strong.copyWith(
                      color: (slow ?? 0) > 0 ? FrameGraph.slow : null,
                    ),
                  ),
                  Text(' · ${r?.jankSince ?? '—'} total', style: _label),
                ],
              ),
            ),
          ),
        const SizedBox(width: 4),
        Icon(
          collapsed ? Icons.expand_more_rounded : Icons.expand_less_rounded,
          color: _muted,
          size: 18,
        ),
      ],
    );
  }

  Widget _resources(_Reading? r) {
    String pc(double? v) => v == null ? '—' : '${v.round()}%';
    String mb(int? bytes) => bytes == null
        ? '—'
        : bytes >= 1 << 30
        ? '${(bytes / (1 << 30)).toStringAsFixed(1)}G'
        : '${(bytes / (1 << 20)).round()}M';
    Widget stat(String name, String value) => Expanded(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(text: '$name  ', style: _label),
              TextSpan(text: value, style: _strong),
            ],
          ),
        ),
      ),
    );
    return Column(
      children: [
        Row(
          children: [
            stat('CPU', pc(r?.cpu)),
            stat('UI', pc(r?.ui)),
            stat('Raster', pc(r?.raster)),
          ],
        ),
        const SizedBox(height: 5),
        Row(
          children: [
            stat('GPU', pc(r?.gpu)),
            stat('RAM', mb(r?.rss)),
            stat('Free', mb(r?.available)),
          ],
        ),
        const SizedBox(height: 7),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            [
              '${r?.cores ?? '—'} cores',
              '${r?.threads ?? '—'} threads',
              '${r?.tickers ?? '—'} tickers',
              if (r?.temp != null) '${r!.temp!.round()}°C',
            ].join('   ·   '),
            style: _label,
          ),
        ),
      ],
    );
  }
}
