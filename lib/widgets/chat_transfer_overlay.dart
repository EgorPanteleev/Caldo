import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../services/chat_transfer.dart';

String _amount(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

String _count(int bytes, int total) {
  final sent = _amount(bytes);
  final size = _amount(total);
  // Both sides can round to the same tenth with a chunk still to go.
  if (bytes < total && sent == size) return '${bytes * 100 ~/ total}%';
  return '$sent / $size';
}

/// The ring turns independently of the payload fraction. A stalled request
/// keeps moving without claiming any extra bytes.
class ChatTransferOverlay extends StatelessWidget {
  final ChatTransfer transfer;
  final String? label;
  final double top;

  const ChatTransferOverlay(
    this.transfer, {
    super.key,
    this.label,
    this.top = 0,
  });

  // Keep the size clear of the viewer's title and Back button.
  static Widget? viewer(ChatTransfer? transfer) => transfer == null
      ? null
      : SafeArea(child: ChatTransferOverlay(transfer, top: 72));

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: transfer,
    builder: (context, progress, _) {
      if (progress == null) return const SizedBox.shrink();
      final (:bytes, :total) = progress;
      final known = total != null && total > 0;
      // The HTTP client can buffer the entire file before Storage replies.
      final confirming = label != null && known && bytes >= total;
      final fraction = known && bytes > 0 && !confirming
          ? (bytes / total).clamp(0.0, 1.0)
          : null;
      final text = confirming
          ? S.of(context).chatConfirmingUpload
          : known
          ? _count(bytes, total)
          : _amount(bytes);
      return Stack(
        alignment: Alignment.center,
        children: [
          Positioned(
            top: top + 8,
            left: 8,
            right: 8,
            child: IgnorePointer(
              child: Align(
                alignment: Alignment.topLeft,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3,
                      ),
                      child: Text(
                        text,
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          height: 1.25,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Semantics(
            button: true,
            label: S.of(context).cancel,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: transfer.cancel,
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  color: Colors.black54,
                  shape: BoxShape.circle,
                ),
                child: SizedBox.square(
                  dimension: 54,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      _TransferRing(fraction, confirming ? text : label),
                      const Icon(
                        Icons.close_rounded,
                        color: Colors.white,
                        size: 26,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

class _TransferRing extends StatefulWidget {
  final double? fraction;
  final String? label;
  const _TransferRing(this.fraction, this.label);

  @override
  State<_TransferRing> createState() => _TransferRingState();
}

class _TransferRingState extends State<_TransferRing>
    with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1760),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _turn.stop();
    } else if (!_turn.isAnimating) {
      _turn.repeat();
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: RotationTransition(
      turns: _turn,
      child: SizedBox.square(
        dimension: 46,
        child: CircularProgressIndicator(
          semanticsLabel: widget.label,
          semanticsValue: widget.fraction == null ? '' : null,
          value: widget.fraction ?? .22,
          color: Colors.white,
          backgroundColor: Colors.transparent,
          padding: EdgeInsets.zero,
          strokeCap: StrokeCap.round,
          strokeWidth: 3,
        ),
      ),
    ),
  );
}
