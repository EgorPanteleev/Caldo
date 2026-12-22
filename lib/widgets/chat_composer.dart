import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/strings.dart';
import '../mcp/agents.dart' show sizeWord;
import '../models/task.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../utils/platform.dart';
import 'bar_room.dart';
import 'chat_formatting.dart';
import 'chat_send_surface.dart';
import 'control_motion.dart';
import 'photo_viewer.dart';
import 'surface_box.dart';

/// An expanded or compact editor. The host supplies draft controllers and
/// decides which actions are available for the current chat.
class ChatComposer extends StatelessWidget {
  final Key inputKey;
  final TextEditingController controller;
  final FocusNode focus;
  final UndoHistoryController undo;
  final Widget? contextBar;
  final bool richText;
  final VoidCallback onExpand;
  final VoidCallback? onCollapse;
  final VoidCallback onSend;

  /// While a turn is under way: the button, with nothing written, stops it.
  final VoidCallback? onStop;
  final String? stopLabel;

  /// The button held (or right-clicked) with something written: it is
  /// left to be said later.
  final VoidCallback? onLater;

  final VoidCallback? onAttach;

  /// A chat not begun yet: Send is a play button that starts it while
  /// nothing is written.
  final VoidCallback? onStart;
  final String? requestLabel;
  final bool requestQueued;
  final bool stopping;

  /// What goes with the next message, over the field; [sending] while it
  /// goes up.
  final List<Attachment> files;

  /// Supplies a local preview when the host still has the original.
  final ImageProvider? Function(Attachment)? imageFor;
  final bool sending;
  final ValueChanged<Attachment>? onUnattach;

  const ChatComposer({
    super.key,
    required this.inputKey,
    required this.controller,
    required this.focus,
    required this.undo,
    this.contextBar,
    required this.richText,
    required this.onExpand,
    required this.onCollapse,
    required this.onSend,
    this.onStop,
    this.stopLabel,
    this.onLater,
    this.onAttach,
    this.onStart,
    this.requestLabel,
    this.requestQueued = false,
    this.stopping = false,
    this.files = const [],
    this.imageFor,
    this.sending = false,
    this.onUnattach,
  });

  static const _buttonSize = 48.0;
  static const _inset = 3.0;
  static const _top = 2.0;
  static const _textPadding = EdgeInsets.fromLTRB(16, 14, 6, 14);

  bool _canExpand(BuildContext context, TextStyle style, double fieldWidth) {
    if (controller.text.isEmpty) return false;
    final painter = TextPainter(
      text: TextSpan(text: controller.text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 3,
    );
    // The editable keeps a 2pt cursor and a 1pt gap at the end of a line.
    painter.layout(
      maxWidth: (fieldWidth - _textPadding.horizontal - 3).clamp(
        0.0,
        double.infinity,
      ),
    );
    final threeLines = painter.computeLineMetrics().length == 3;
    painter.dispose();
    return threeLines;
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final theme = Theme.of(context);
    final style =
        (theme.useMaterial3
                ? theme.textTheme.bodyLarge!
                : theme.textTheme.titleMedium!)
            .copyWith(color: p.text, fontSize: 15);
    final expanded = onCollapse != null;
    final field = CallbackShortcuts(
      // Enter sends on a desktop; Shift+Enter is a new line.
      bindings: {
        if (onDesktop) const SingleActivator(LogicalKeyboardKey.enter): onSend,
        if (richText)
          for (final format in ChatFormat.values)
            if (format.key case final key?) ...{
              SingleActivator(key, control: true): () =>
                  format.apply(controller),
              SingleActivator(key, meta: true): () => format.apply(controller),
            },
      },
      child: TextField(
        key: inputKey,
        controller: controller,
        focusNode: focus,
        undoController: undo,
        contextMenuBuilder: (context, field) {
          if (!richText ||
              !controller.selection.isValid ||
              controller.selection.isCollapsed) {
            return SystemContextMenu.isSupportedByField(field)
                ? SystemContextMenu.editableText(editableTextState: field)
                : AdaptiveTextSelectionToolbar.editableText(
                    editableTextState: field,
                  );
          }
          return AdaptiveTextSelectionToolbar.buttonItems(
            anchors: field.contextMenuAnchors,
            buttonItems: [
              ...field.contextMenuButtonItems,
              for (final format in ChatFormat.values)
                ContextMenuButtonItem(
                  label: format.label(s),
                  onPressed: () {
                    field.hideToolbar();
                    format.apply(controller);
                  },
                ),
            ],
          );
        },
        expands: expanded,
        minLines: expanded ? null : 1,
        maxLines: expanded ? null : 5,
        textAlignVertical: TextAlignVertical.top,
        textInputAction: TextInputAction.newline,
        keyboardAppearance: Brightness.dark,
        style: style,
        decoration: InputDecoration(
          hintText: s.chatMessage,
          hintStyle: TextStyle(color: p.muted),
          isDense: true,
          filled: false,
          constraints: const BoxConstraints(minHeight: _buttonSize),
          contentPadding: expanded
              ? const EdgeInsets.symmetric(horizontal: 16, vertical: 14)
              : _textPadding,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
        ),
      ),
    );
    final attach = onAttach == null
        ? null
        : IconButton(
            icon: const Icon(Icons.attach_file_rounded),
            color: p.muted,
            tooltip: s.chatAttachFiles,
            onPressed: sending
                ? null
                : () {
                    HapticFeedback.selectionClick();
                    onAttach!();
                  },
          );
    final send = ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final written = controller.text.trim().isNotEmpty;
        final ready = written || files.isNotEmpty;
        if (requestLabel case final label? when !ready) {
          return ChatSendSurface(
            child: Tooltip(
              message: label,
              excludeFromSemantics: true,
              child: Semantics(
                label: label,
                liveRegion: true,
                child: SizedBox.square(
                  dimension: _buttonSize,
                  child: stopping
                      ? const Icon(Icons.stop_rounded)
                      : Center(child: _SendProgress(queued: requestQueued)),
                ),
              ),
            ),
          );
        }
        // A chat not begun has one button: Start while the field is
        // empty, Send once something is in it.
        if (onStart case final onStart? when !ready) {
          return ChatSendSurface(
            child: InkWell(
              key: const ValueKey('heldStart'),
              customBorder: const CircleBorder(),
              onTap: sending ? null : onStart,
              child: Tooltip(
                message: s.chatStartNow,
                child: const SizedBox.square(
                  dimension: _buttonSize,
                  child: Icon(Icons.play_arrow_rounded),
                ),
              ),
            ),
          );
        }
        final stop = onStop != null && !ready;
        final emphasized = ready && !sending;
        final later = onLater != null && written && !sending
            ? () {
                HapticFeedback.mediumImpact();
                onLater!();
              }
            : null;
        return ChatSendSurface(
          ready: emphasized,
          quiet: !emphasized && !stop,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: sending
                ? null
                : stop
                ? onStop
                : () {
                    HapticFeedback.selectionClick();
                    onSend();
                  },
            onLongPress: later,
            onSecondaryTap: later,
            child: Tooltip(
              message: stop ? (stopLabel ?? s.chatInterrupt) : s.chatSendNow,
              // Leave the long press to the scheduling action.
              triggerMode: later == null
                  ? TooltipTriggerMode.longPress
                  : TooltipTriggerMode.manual,
              child: SizedBox.square(
                dimension: _buttonSize,
                child: sending
                    ? const Center(child: _SendProgress(queued: false))
                    : Icon(
                        stop ? Icons.stop_rounded : Icons.arrow_upward_rounded,
                      ),
              ),
            ),
          ),
        );
      },
    );
    final previews = ControlReveal(
      open: files.isNotEmpty,
      child: SizedBox(
        height: ChatAttachmentChip.stripHeight(context),
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
          children: [
            for (final a in files)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChatAttachmentChip(
                  file: a,
                  image: imageFor?.call(a),
                  onRemove: sending || onUnattach == null
                      ? null
                      : () => onUnattach!(a),
                ),
              ),
          ],
        ),
      ),
    );

    if (expanded) {
      return TextFieldTapRegion(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton.filledTonal(
                    onPressed: onCollapse,
                    tooltip: s.chatCollapseComposer,
                    icon: const BackButtonIcon(),
                  ),
                  ValueListenableBuilder(
                    valueListenable: undo,
                    builder: (context, history, _) => Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.undo_rounded),
                          tooltip: s.chatUndo,
                          onPressed: history.canUndo ? undo.undo : null,
                        ),
                        IconButton(
                          icon: const Icon(Icons.redo_rounded),
                          tooltip: s.chatRedo,
                          onPressed: history.canRedo ? undo.redo : null,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            ?contextBar,
            Expanded(child: field),
            previews,
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
              child: Row(children: [?attach, const Spacer(), send]),
            ),
          ],
        ),
      );
    }

    final compact = LayoutBuilder(
      builder: (context, box) => Stack(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(child: field),
              if (attach != null)
                SizedBox.square(dimension: _buttonSize, child: attach),
              send,
            ],
          ),
          Positioned(
            top: 0,
            right: 0,
            bottom: _buttonSize,
            width: _buttonSize,
            child: ListenableBuilder(
              listenable: controller,
              builder: (context, _) {
                final buttons = 1 + (attach == null ? 0 : 1);
                final fieldWidth = box.maxWidth - buttons * _buttonSize;
                if (!_canExpand(context, style, fieldWidth)) {
                  return const SizedBox.shrink();
                }
                return Align(
                  alignment: Alignment.topCenter,
                  child: IconButton(
                    icon: const Icon(Icons.open_in_full_rounded, size: 18),
                    color: p.muted,
                    tooltip: s.chatExpandComposer,
                    onPressed: onExpand,
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
    final radius = BorderRadius.circular(28);
    return TextFieldTapRegion(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?contextBar,
          previews,
          Padding(
            padding: const EdgeInsets.fromLTRB(10, _top, 10, 8),
            child: SurfaceBox(
              surface: Surface.messageBar,
              radius: radius,
              child: Material(
                color: Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: radius,
                  side: BorderSide(
                    color: BarRoom.rim(p),
                    width: BarRoom.rimWidth,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(_inset),
                  child: compact,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SendProgress extends StatelessWidget {
  final bool queued;

  const _SendProgress({required this.queued});

  @override
  Widget build(BuildContext context) => queued
      ? const Icon(Icons.schedule_rounded, size: 20)
      : SizedBox.square(
          dimension: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: AppTheme.of(context).muted,
          ),
        );
}

/// A photo or file waiting to go with the message: a photo's own picture,
/// else an icon; tap the photo to open it or × to leave the file out.
class ChatAttachmentChip extends StatelessWidget {
  final Attachment file;
  final ImageProvider? image;
  final VoidCallback? onRemove;

  const ChatAttachmentChip({
    super.key,
    required this.file,
    this.image,
    this.onRemove,
  });

  static const _nameSize = 13.0;
  static const _detailSize = 11.0;
  static const _lineHeight = 1.2;

  static double stripHeight(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    final name = (scale.scale(_nameSize) * _lineHeight).ceilToDouble();
    final size = (scale.scale(_detailSize) * _lineHeight).ceilToDouble();
    // Padding inside and around the chip, plus its thumbnail or two lines.
    return 16 + (name + size).clamp(32.0, double.infinity);
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final image = this.image;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final preview = image == null
        ? null
        : ResizeImage(image, width: (32 * dpr).round());
    return SurfaceBox(
      surface: Surface.chips,
      radius: BorderRadius.circular(12),
      colour: p.field,
      rim: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
      child: Material(
        color: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        clipBehavior: Clip.antiAlias,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              onTap: image == null
                  ? null
                  : () => showPhotoViewer(
                      context,
                      image: () => image,
                      preview: preview,
                      previewSide: 96,
                      name: file.name,
                    ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 0, 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox.square(
                        dimension: 32,
                        child: preview == null
                            ? _icon(p)
                            : Image(
                                // Decode only the thumbnail until it is opened.
                                image: preview,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => _icon(p),
                              ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 140),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            file.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.text,
                              fontSize: _nameSize,
                              height: _lineHeight,
                            ),
                          ),
                          Text(
                            sizeWord(file.size),
                            maxLines: 1,
                            style: TextStyle(
                              color: p.muted,
                              fontSize: _detailSize,
                              height: _lineHeight,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox.square(
              dimension: 32,
              child: onRemove == null
                  ? null
                  : IconButton(
                      padding: EdgeInsets.zero,
                      iconSize: 16,
                      tooltip: S.of(context).delete,
                      onPressed: onRemove,
                      icon: Icon(Icons.close_rounded, color: p.muted),
                    ),
            ),
            const SizedBox(width: 2),
          ],
        ),
      ),
    );
  }

  Widget _icon(AppPalette p) => ColoredBox(
    color: p.panelHi,
    child: Icon(
      file.isImage ? Icons.image_outlined : Icons.insert_drive_file_outlined,
      size: 18,
      color: p.muted,
    ),
  );
}

/// The source message above the composer while replying or editing.
class ChatMessageContextBar extends StatelessWidget {
  final String text;
  final String label;
  final IconData icon;
  final String? details;
  final Widget? action;
  final VoidCallback? onCancel;

  const ChatMessageContextBar({
    super.key,
    required this.text,
    required this.label,
    required this.icon,
    required this.onCancel,
    this.details,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final preview = Text(
      text.trim().split('\n').first,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: p.text, fontSize: 14),
    );
    final details = this.details;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
      child: SurfaceBox(
        surface: Surface.actionBars,
        radius: BorderRadius.circular(14),
        colour: p.field,
        rim: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
        child: Container(
          height: 40,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(14)),
          child: Row(
            children: [
              const SizedBox(width: 12),
              Icon(icon, size: 16, color: p.muted),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  color: p.muted,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: details == null
                    ? preview
                    : Tooltip(message: details, child: preview),
              ),
              ?action,
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                tooltip: MaterialLocalizations.of(context).cancelButtonLabel,
                onPressed: onCancel,
                icon: Icon(Icons.close_rounded, color: p.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
