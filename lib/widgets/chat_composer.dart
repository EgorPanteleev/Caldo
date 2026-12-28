import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/strings.dart';
import 'package:caldo_worker/mcp/agents.dart' show sizeWord;
import 'package:caldo_worker/models/task.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../utils/platform.dart';
import 'bar_room.dart';
import 'chat_formatting.dart';
import 'chat_send_surface.dart';
import 'desk.dart';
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

  /// The split pane supplies the full-width surface behind this editor.
  final bool flush;

  /// The transcript scrolls behind the compact editor.
  final bool floating;

  /// Grow from the compact bar while the transcript stays in place behind it.
  final ({Animation<double> progress, double height})? expansion;
  final VoidCallback onExpand;
  final VoidCallback? onCollapse;
  final VoidCallback onSend;

  /// A live shell can keep editing the prompt after the field has cleared.
  final KeyEventResult Function(KeyEvent)? onShellKey;

  /// While a turn is under way: the button, with nothing written, stops it.
  final VoidCallback? onStop;
  final String? stopLabel;

  /// The button held (or right-clicked) with something written: it is
  /// left to be said later.
  final VoidCallback? onLater;

  final VoidCallback? onAttach;

  /// True if the clipboard contained an image and the paste was handled.
  final Future<bool> Function()? onPasteImage;
  final ImageProvider? Function(Attachment)? attachmentImage;

  /// A chat not begun yet: Send is a play button that starts it while
  /// nothing is written.
  final VoidCallback? onStart;
  final String? status;
  final bool stopping;
  final bool starting;

  /// What goes with the next message, over the field.
  final List<Attachment> files;

  final bool sending;
  final bool editing;
  final ValueChanged<Attachment>? onUnattach;

  const ChatComposer({
    super.key,
    required this.inputKey,
    required this.controller,
    required this.focus,
    required this.undo,
    this.contextBar,
    required this.richText,
    this.flush = false,
    this.floating = true,
    this.expansion,
    required this.onExpand,
    required this.onCollapse,
    required this.onSend,
    this.onShellKey,
    this.onStop,
    this.stopLabel,
    this.onLater,
    this.onAttach,
    this.onPasteImage,
    this.attachmentImage,
    this.onStart,
    this.status,
    this.starting = false,
    this.stopping = false,
    this.files = const [],
    this.sending = false,
    this.editing = false,
    this.onUnattach,
  });

  static const phoneHeight = 44.0;
  static const _buttonSize = 48.0;
  static const _phoneInset = (_buttonSize - phoneHeight) / 2;
  static const _inset = 3.0;
  static const _top = 2.0;

  bool _canExpand(BuildContext context, TextStyle style, double textWidth) {
    if (controller.text.isEmpty) return false;
    final painter = TextPainter(
      text: TextSpan(text: controller.text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 3,
    );
    // The editable keeps a 2pt cursor and a 1pt gap at the end of a line.
    painter.layout(maxWidth: (textWidth - 3).clamp(0.0, double.infinity));
    final threeLines = painter.computeLineMetrics().length == 3;
    painter.dispose();
    return threeLines;
  }

  KeyEventResult _onEnter(FocusNode _, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (!const SingleActivator(
          LogicalKeyboardKey.enter,
        ).accepts(event, keyboard) &&
        !const SingleActivator(
          LogicalKeyboardKey.numpadEnter,
        ).accepts(event, keyboard)) {
      // Shift+Enter stays with the multiline editor.
      if (onCollapse == null && !sending && onShellKey != null) {
        return onShellKey!(event);
      }
      return KeyEventResult.ignored;
    }
    final value = controller.value;
    if (value.isComposingRangeValid && !value.composing.isCollapsed) {
      // The IME uses Enter to confirm its current text.
      return KeyEventResult.skipRemainingHandlers;
    }
    if (!sending && event is KeyDownEvent) onSend();
    return KeyEventResult.handled;
  }

  Widget _expandedEditor(
    BuildContext context, {
    required Widget toolbar,
    required Widget input,
    required Widget actions,
    required Widget? attachments,
  }) {
    final progress =
        expansion?.progress ?? const AlwaysStoppedAnimation<double>(1);
    // Reveal the controls out of the growing space, leaving the draft visible
    // even when the editor is still only as tall as the compact bar.
    final editor = TextFieldTapRegion(
      child: Column(
        children: [
          SizeTransition(
            sizeFactor: progress,
            child: SafeArea(
              bottom: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [toolbar, ?contextBar],
              ),
            ),
          ),
          Expanded(child: input),
          SizeTransition(
            sizeFactor: progress,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ?attachments,
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
                  child: actions,
                ),
              ],
            ),
          ),
        ],
      ),
    );
    final ground = SurfaceBox.groundColourOf(context);
    final bar = flush
        ? ground
        : Color.alphaBlend(
            SurfaceBox.fillWithoutNoise(
              SurfaceBox.drawnOf(context, Surface.messageBar),
            ),
            ground,
          );
    final radius = ChatSendGlyph.usesPlaneOf(context) ? 28.0 : phoneHeight / 2;
    return LayoutBuilder(
      builder: (context, box) {
        final travel = (box.maxHeight - (expansion?.height ?? 0)).clamp(
          0.0,
          box.maxHeight,
        );
        return AnimatedBuilder(
          animation: progress,
          child: editor,
          builder: (context, child) {
            final remaining = 1 - progress.value;
            final inset = flush ? 0.0 : remaining;
            return IgnorePointer(
              ignoring: progress.status == AnimationStatus.reverse,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  10 * inset,
                  travel * remaining + _top * inset,
                  10 * inset,
                  8 * inset,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(radius * inset),
                  clipBehavior: inset == 0 ? Clip.none : Clip.antiAlias,
                  child: ColoredBox(
                    // Once the transcript is offstage, expose the real Screens texture.
                    color: remaining == 0
                        ? Colors.transparent
                        : Color.lerp(ground, bar, remaining)!,
                    child: child,
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final theme = Theme.of(context);
    final shell = onShellKey != null;
    final usePlane = ChatSendGlyph.usesPlaneOf(context);
    final style =
        (theme.useMaterial3
                ? theme.textTheme.bodyLarge!
                : theme.textTheme.titleMedium!)
            .copyWith(
              color: p.text,
              fontSize: Desk.chatTextSizeOf(context),
              fontFamily: shell ? 'JetBrains Mono' : null,
            );
    final expanded = onCollapse != null;
    final phone = !flush && !expanded && !usePlane;
    final padding = flush
        ? EdgeInsets.fromLTRB(onAttach == null ? 16 : 4, 11, 6, 11)
        : EdgeInsets.fromLTRB(16, phone ? 12 : 14, 6, phone ? 12 : 14);
    final sendInset = phone ? _phoneInset + _inset : 0.0;
    final editor = CallbackShortcuts(
      bindings: {
        if (richText && !sending)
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
        readOnly: sending,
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
        autocorrect: !shell,
        enableSuggestions: !shell,
        enableIMEPersonalizedLearning: !shell,
        textInputAction: shell && !expanded
            ? TextInputAction.send
            : TextInputAction.newline,
        // Keep the keyboard up for the next command.
        onEditingComplete: shell && !expanded
            ? controller.clearComposing
            : null,
        onSubmitted: shell && !expanded && !sending ? (_) => onSend() : null,
        keyboardAppearance: Brightness.dark,
        style: style,
        decoration: InputDecoration(
          hintText: shell ? s.shellCommand : s.chatMessage,
          hintStyle: TextStyle(color: p.muted),
          // A dense field leaves the extra height of a 48pt tap target
          // below the text. Let the phone field split it above and below.
          isDense: !phone,
          filled: false,
          constraints: const BoxConstraints(minHeight: _buttonSize),
          contentPadding: expanded
              ? const EdgeInsets.symmetric(horizontal: 16, vertical: 14)
              : padding,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
        ),
      ),
    );
    final field = onDesktop || shell && !expanded
        ? Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _onEnter,
            child: editor,
          )
        : editor;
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
    final ShapeBorder sendShape = flush
        ? const RoundedRectangleBorder()
        : const CircleBorder();
    final send = ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final written = controller.text.trim().isNotEmpty;
        final ready = !sending && (shell || written || files.isNotEmpty);
        // A chat not begun has one button: Start while the field is
        // empty, Send once something is in it.
        if (onStart case final onStart?
            when !editing && !ready && !starting && !stopping && !sending) {
          return ChatSendSurface(
            inset: sendInset,
            flush: flush,
            child: InkWell(
              key: const ValueKey('heldStart'),
              customBorder: sendShape,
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
        if (sending && (editing || onStop == null && !stopping)) {
          return ChatSendSurface(
            inset: sendInset,
            flush: flush,
            child: SizedBox.square(
              dimension: _buttonSize,
              child: Center(
                child: MediaQuery.disableAnimationsOf(context)
                    ? const Icon(Icons.cloud_upload_outlined)
                    : SizedBox.square(
                        dimension: 21,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          semanticsLabel: status ?? s.chatSending,
                        ),
                      ),
              ),
            ),
          );
        }
        final stop =
            !editing && (onStop != null || stopping || starting) && !ready;
        final emphasized = ready && !stop;
        final later = onLater != null && emphasized && written
            ? () {
                HapticFeedback.mediumImpact();
                onLater!();
              }
            : null;
        return ChatSendSurface(
          inset: sendInset,
          flush: flush,
          ready: emphasized,
          quiet: !emphasized && !stop,
          accentIcon: usePlane,
          child: InkWell(
            customBorder: sendShape,
            onTap: stop
                ? (stopping ? null : onStop)
                : () {
                    HapticFeedback.selectionClick();
                    onSend();
                  },
            onLongPress: later,
            onSecondaryTap: later,
            child: Tooltip(
              message: stop
                  ? (stopping ? s.chatStopping : stopLabel ?? s.chatInterrupt)
                  : editing
                  ? s.save
                  : s.chatSendNow,
              // Leave the long press to the scheduling action.
              triggerMode: later == null
                  ? TooltipTriggerMode.longPress
                  : TooltipTriggerMode.manual,
              child: SizedBox.square(
                dimension: _buttonSize,
                child: stop
                    ? const Icon(Icons.stop_rounded)
                    : editing
                    ? const Icon(Icons.check_rounded)
                    : shell
                    ? const Icon(Icons.keyboard_return_rounded)
                    : usePlane
                    ? const ChatSendGlyph()
                    : const Icon(Icons.arrow_upward_rounded),
              ),
            ),
          ),
        );
      },
    );
    final attachments = files.isEmpty || sending
        ? null
        : SizedBox(
            height: ChatAttachmentChip.stripHeight(context),
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
              children: [
                for (final file in files)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChatAttachmentChip(
                      file: file,
                      image: attachmentImage?.call(file),
                      onRemove: onUnattach == null
                          ? null
                          : () => onUnattach!(file),
                    ),
                  ),
              ],
            ),
          );

    final pasteImage = onPasteImage;
    final input = pasteImage == null || sending || !onDesktop
        ? field
        : Actions(
            actions: {
              PasteTextIntent: _PasteChatImage(context, focus, pasteImage),
            },
            child: field,
          );
    if (expanded) {
      final toolbar = Padding(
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
      );
      return _expandedEditor(
        context,
        toolbar: toolbar,
        input: input,
        actions: Row(children: [?attach, const Spacer(), send]),
        attachments: attachments,
      );
    }

    final attachButton = attach == null
        ? null
        : SizedBox.square(dimension: _buttonSize, child: attach);
    final compact = LayoutBuilder(
      builder: (context, box) => Stack(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (flush) ?attachButton,
              Expanded(child: input),
              if (!flush) ?attachButton,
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
                final textWidth =
                    box.maxWidth - buttons * _buttonSize - padding.horizontal;
                if (!_canExpand(context, style, textWidth)) {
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
    if (flush) {
      return TextFieldTapRegion(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [?contextBar, ?attachments, compact],
        ),
      );
    }
    final radius = BorderRadius.circular(phone ? phoneHeight / 2 : 28);
    final rim = BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth);
    final bar = SurfaceBox(
      surface: Surface.messageBar,
      frostOnGround: !floating,
      opaqueBackdrop: true,
      radius: radius,
      rim: phone ? rim : null,
      child: phone
          ? const SizedBox.expand()
          : Material(
              color: Colors.transparent,
              shape: RoundedRectangleBorder(borderRadius: radius, side: rim),
              child: Padding(
                padding: const EdgeInsets.all(_inset),
                child: compact,
              ),
            ),
    );
    // On phones let the 48pt tap targets extend past the painted pill.
    final overhang = phone ? _phoneInset : 0.0;
    return TextFieldTapRegion(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?contextBar,
          ?attachments,
          Padding(
            padding: EdgeInsets.fromLTRB(10, _top, 10 - overhang, 8 - overhang),
            child: phone
                ? Stack(
                    children: [
                      Positioned.fill(
                        top: overhang,
                        bottom: overhang,
                        right: overhang,
                        child: bar,
                      ),
                      Material(type: MaterialType.transparency, child: compact),
                    ],
                  )
                : bar,
          ),
        ],
      ),
    );
  }
}

/// Extends the editor's keyboard paste without duplicating text editing.
class _PasteChatImage extends Action<PasteTextIntent> {
  final BuildContext context;
  final FocusNode focus;
  final Future<bool> Function() pasteImage;

  _PasteChatImage(this.context, this.focus, this.pasteImage);

  @override
  Future<void> invoke(PasteTextIntent intent) async {
    // Flutter only exposes the default action during this invocation.
    final pasteText = callingAction;
    if (!await pasteImage() && context.mounted && focus.hasFocus) {
      pasteText?.invoke(intent);
    }
  }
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
  final Color? iconColour;
  final String? details;
  final Widget? action;
  final VoidCallback? onCancel;
  final VoidCallback? onJump;
  final bool flush;

  const ChatMessageContextBar({
    super.key,
    required this.text,
    required this.label,
    required this.icon,
    required this.onCancel,
    this.iconColour,
    this.onJump,
    this.details,
    this.action,
    this.flush = false,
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
    final accent = AppTheme.accentOf(context).color;
    final ink = onJump == null ? p.muted : Color.lerp(accent, p.text, 0.4)!;
    final row = Row(
      children: [
        const SizedBox(width: 12),
        Icon(icon, size: 16, color: iconColour ?? ink),
        const SizedBox(width: 8),
        Text(
          label,
          style: TextStyle(
            color: ink,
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
    );
    final bar = SizedBox(
      height: 40,
      child: onJump == null
          ? row
          : Semantics(
              label: S.of(context).chatJumpToOriginal,
              button: true,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: onJump,
                  child: ColoredBox(
                    color: accent.withValues(alpha: 0.12),
                    child: row,
                  ),
                ),
              ),
            ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
      child: flush
          ? bar
          : SurfaceBox(
              surface: Surface.actionBars,
              radius: BorderRadius.circular(14),
              colour: p.field,
              rim: BorderSide(color: BarRoom.rim(p), width: BarRoom.rimWidth),
              child: bar,
            ),
    );
  }
}
