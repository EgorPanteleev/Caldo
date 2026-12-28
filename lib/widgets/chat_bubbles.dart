import 'dart:io';
import 'dart:math' show max;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../l10n/strings.dart';
import 'package:caldo_worker/services/chat_files.dart';
import '../presentation/transcript_layout.dart';
import '../services/chat_photos.dart';
import '../services/chat_transfer.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart' show Surface;
import '../utils/dates.dart';
import '../utils/platform.dart';
import 'chat_bubble_frame.dart';
import 'chat_transfer_overlay.dart';
import 'chat_video.dart';
import 'desk.dart';
import 'markdown_text.dart';
import 'photo_viewer.dart';
import 'surface_box.dart';

/// The photo cache and reader supplied by the bubble's host.
typedef ChatBubbleMedia = ({
  Future<ChatPhoto> Function(String key, {bool refresh, int? bytes}) load,
  ChatTransfer? Function(String key) download,
  Future<File> Function(String key, int? bytes) video,
  ChatPhoto? Function(String key) known,
});

/// "14:05" today, "Yesterday 14:05" or "Nov 20 14:05" before — on the
/// app's clock.
String chatTimeLabel(BuildContext context, DateTime at) {
  final time = Dates.time(at, h24: MediaQuery.alwaysUse24HourFormatOf(context));
  return DateUtils.isSameDay(at, DateTime.now())
      ? time
      : '${Dates.dayWord(at) ?? Dates.shortDay(at)} $time';
}

/// "14:05": the day is on its pill above.
String _time(BuildContext context, DateTime at) =>
    Dates.time(at, h24: MediaQuery.alwaysUse24HourFormatOf(context));

/// The point in the transcript that opened the menu, in global coordinates.
/// Reaction buttons and accessibility actions can use the bubble centre.
typedef MessageTap = ({BuildContext bubble, Offset? position});

class _MessageActions extends StatelessWidget {
  final ValueChanged<MessageTap> onActions;
  final Widget child;

  final bool holdForMenu;

  const _MessageActions({
    required this.onActions,
    this.holdForMenu = false,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTapUp: (tap) =>
        onActions((bubble: context, position: tap.globalPosition)),
    onLongPressStart: holdForMenu
        ? (press) =>
              onActions((bubble: context, position: press.globalPosition))
        : null,
    onSecondaryTapUp: (tap) =>
        onActions((bubble: context, position: tap.globalPosition)),
    child: child,
  );
}

typedef ChatSendLift = ({Offset origin, Animation<double> motion});

/// Paint the real bubble along its path while the list lays it out in its
/// final slot. This keeps scroll extent, selection and delivery state on
/// the same row throughout the send.
class ChatMessageLift extends SingleChildRenderObjectWidget {
  final ChatSendLift? lift;

  const ChatMessageLift({super.key, required this.lift, required super.child});

  @override
  RenderProxyBox createRenderObject(BuildContext context) =>
      _RenderMessageLift(lift);

  @override
  void updateRenderObject(BuildContext context, RenderProxyBox renderObject) =>
      (renderObject as _RenderMessageLift).lift = lift;
}

class _RenderMessageLift extends RenderProxyBox {
  _RenderMessageLift(this._lift);

  ChatSendLift? _lift;

  set lift(ChatSendLift? value) {
    if (value == _lift) return;
    if (attached) _lift?.motion.removeListener(_moved);
    _lift = value;
    if (attached) _lift?.motion.addListener(_moved);
    _moved();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _lift?.motion.addListener(_moved);
  }

  @override
  void detach() {
    _lift?.motion.removeListener(_moved);
    super.detach();
  }

  void _moved() {
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  Offset get _shift {
    final lift = _lift;
    if (lift == null || lift.motion.isCompleted) return Offset.zero;
    final remaining = 1 - Curves.easeOutCubic.transform(lift.motion.value);
    return globalToLocal(lift.origin) * remaining;
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      super.paint(context, offset + _shift);

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final shift = _shift;
    transform.translateByDouble(shift.dx, shift.dy, 0, 1);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintOffset(
        offset: _shift,
        position: position,
        hitTest: (result, position) =>
            super.hitTest(result, position: position),
      );
}

/// A chat input from the user, a subscription, or another assistant.
class OutgoingChatBubble extends StatelessWidget {
  final BubbleGroup group;
  final String text;
  final Object? files;
  final ChatUpload? uploaded;
  final ChatBubbleMedia media;
  final Object? sender;
  final ChatSendLift? lift;
  final ValueChanged<String>? onQuote;

  /// Where the user's own bubble sits in the transcript row.
  final Alignment alignment;

  /// When it was said, in the corner of the user's own bubble.
  final DateTime? at;

  /// Whether the agent has answered it since: two ticks, not one.
  final bool read;

  /// Whether the worker has yet to confirm the message.
  final bool pending;

  /// Whether the user has edited it since it was sent.
  final bool edited;

  /// A tap on the user's own bubble: what can be done to it.
  final ValueChanged<MessageTap>? onTap;

  const OutgoingChatBubble({
    super.key,
    this.group = const BubbleGroup(),
    required this.text,
    required this.media,
    this.files,
    this.uploaded,
    this.sender,
    this.lift,
    this.onQuote,
    this.alignment = Alignment.centerRight,
    this.at,
    this.read = false,
    this.pending = false,
    this.edited = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final from = sender;
    if (from is! Map) {
      final right = alignment == Alignment.centerRight;
      final bubble = SurfaceBox(
        frame: (child, fill) => ChatBubbleFrame(
          group: group,
          right: right,
          fill: fill,
          child: onTap == null
              ? child
              : _MessageActions(onActions: onTap!, child: child),
        ),
        surface: Surface.bubble,
        colour: p.panelHi,
        child: Padding(
          padding:
              const EdgeInsets.fromLTRB(14, 9, 14, 10) +
              ChatBubbleFrame.inset(right),
          child: _content(
            right: true,
            stamp: at == null && !edited
                ? null
                : _Sent(at: at, read: read, pending: pending, edited: edited),
          ),
        ),
      );
      return _bubble(
        alignment: alignment,
        child: ChatMessageLift(lift: lift, child: bubble),
      );
    }

    final s = S.of(context);
    final title = '${from['title'] ?? ''}'.trim();
    final event = from['event'] != null;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final accent = event
        ? (dark ? const Color(0xFF67C9BF) : const Color(0xFF176B64))
        : (dark ? const Color(0xFFBBA7FF) : const Color(0xFF6248AC));
    final radius = event
        ? const BorderRadius.all(Radius.circular(16))
        : const BorderRadius.only(
            topLeft: Radius.circular(5),
            topRight: Radius.circular(16),
            bottomLeft: Radius.circular(16),
            bottomRight: Radius.circular(16),
          );
    // One of the chat's cards, with the tint of where it came from laid
    // over whatever the cards are set to.
    final card = SurfaceBox(
      surface: Surface.chatCards,
      radius: radius,
      colour: p.panel,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.10),
          borderRadius: radius,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 11),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: event
                ? CrossAxisAlignment.stretch
                : CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    event ? Icons.call_merge : Icons.smart_toy_outlined,
                    size: 15,
                    color: accent,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      event
                          ? s.chatFromEvent(title)
                          : from['chat'] == null || title.isEmpty
                          ? s.chatFromOutside
                          : s.chatFrom(title),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: accent,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              _content(right: false),
            ],
          ),
        ),
      ),
    );
    final message = onTap == null
        ? card
        : _MessageActions(onActions: onTap!, child: card);
    return event
        ? message
        : _bubble(alignment: Alignment.centerLeft, child: message);
  }

  Widget _bubble({required Alignment alignment, required Widget child}) =>
      FractionallySizedBox(
        widthFactor: 0.85,
        alignment: alignment,
        child: Align(alignment: alignment, child: child),
      );

  Widget _content({required bool right, Widget? stamp}) {
    final words = _MessageWords(text: text, stamp: stamp, onQuote: onQuote);
    final sent = files;
    if (sent is! List || sent.isEmpty) {
      return text.isEmpty && stamp != null ? stamp : words;
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: right
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        ChatAttachments(
          media: media,
          files: sent,
          right: right,
          uploaded: uploaded,
        ),
        if (text.trim().isNotEmpty) ...[const SizedBox(height: 2), words],
        if (text.trim().isEmpty && stamp != null) ...[
          const SizedBox(height: 2),
          stamp,
        ],
      ],
    );
  }
}

class _MessageWords extends StatelessWidget {
  final String text;
  final Widget? stamp;

  final ValueChanged<String>? onQuote;

  const _MessageWords({required this.text, this.stamp, this.onQuote});

  @override
  Widget build(BuildContext context) {
    final stamp = this.stamp;
    final size = Desk.chatTextSizeOf(context);
    if (MarkdownText.hasBlockFormatting(text)) {
      final message = MarkdownText(text, size: size, onQuote: onQuote);
      if (stamp == null) return message;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [message, const SizedBox(height: 2), stamp],
      );
    }
    return MarkdownParagraph(
      text,
      TextStyle(color: AppTheme.of(context).text, fontSize: size, height: 1.35),
      builder: stamp == null
          ? null
          : (message) => _MessageWithStamp(message: message, stamp: stamp),
    );
  }
}

/// Lay out the message at its full width so the stamp cannot push words
/// onto another line. Keep the stamp a separate, unselectable widget.
class _MessageWithStamp extends StatelessWidget {
  final Text message;
  final Widget stamp;

  const _MessageWithStamp({required this.message, required this.stamp});

  @override
  Widget build(BuildContext context) {
    final defaults = DefaultTextStyle.of(context);
    final style = defaults.style.merge(message.style);
    final span = TextSpan(
      text: message.data,
      children: message.textSpan == null ? null : [message.textSpan!],
      style: MediaQuery.boldTextOf(context)
          ? style.copyWith(fontWeight: FontWeight.bold)
          : style,
    );
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final heightBehavior =
        defaults.textHeightBehavior ??
        DefaultTextHeightBehavior.maybeOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    return _StampLayout(
      measure: (width) {
        final painter = TextPainter(
          text: span,
          textAlign: defaults.textAlign ?? TextAlign.start,
          textDirection: direction,
          textScaler: scaler,
          textWidthBasis: defaults.textWidthBasis,
          textHeightBehavior: heightBehavior,
          locale: locale,
        )..layout(maxWidth: width);
        final line = painter.computeLineMetrics().last;
        painter.dispose();
        return line;
      },
      children: [message, stamp],
    );
  }
}

class _StampLayout extends MultiChildRenderObjectWidget {
  final ui.LineMetrics Function(double) measure;

  const _StampLayout({required this.measure, required super.children});

  @override
  _RenderStampLayout createRenderObject(BuildContext context) =>
      _RenderStampLayout(measure);

  @override
  void updateRenderObject(BuildContext context, _RenderStampLayout render) {
    render.measure = measure;
  }
}

class _StampParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderStampLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _StampParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _StampParentData> {
  ui.LineMetrics Function(double) _measure;

  _RenderStampLayout(this._measure);

  set measure(ui.LineMetrics Function(double) value) {
    _measure = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _StampParentData) {
      child.parentData = _StampParentData();
    }
  }

  @override
  void performLayout() {
    final message = firstChild!;
    final stamp = lastChild!;
    final loose = constraints.loosen();
    message.layout(loose, parentUsesSize: true);
    stamp.layout(loose, parentUsesSize: true);
    final line = _measure(loose.maxWidth);
    final inlineWidth = line.left + line.width + 8 + stamp.size.width;
    final fits =
        inlineWidth <= loose.maxWidth && stamp.size.height <= line.height;
    size = constraints.constrain(
      Size(
        max(message.size.width, fits ? inlineWidth : stamp.size.width),
        message.size.height + (fits ? 0 : 2 + stamp.size.height),
      ),
    );
    (stamp.parentData! as _StampParentData).offset = Offset(
      size.width - stamp.size.width,
      size.height - stamp.size.height,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

class ChatAttachments extends StatelessWidget {
  final ChatBubbleMedia media;
  final List files;
  final ChatUpload? uploaded;
  final bool right;

  /// Start the attachment stack at the left of the conversation.
  final bool alignLeft;

  /// Only standalone photos form bubbles. Inline previews are already
  /// inside the enclosing message.
  final BubbleGroup? group;
  final String caption;
  final ValueChanged<String>? onQuote;
  final DateTime? at;
  final bool stamp;
  final ValueChanged<MessageTap>? onActions;

  /// A selectable message handles the hold around the whole attachment.
  final bool holdForMenu;

  const ChatAttachments({
    super.key,
    required this.media,
    required this.files,
    this.uploaded,
    this.right = false,
    this.alignLeft = false,
    this.group,
    this.caption = '',
    this.onQuote,
    this.at,
    this.stamp = false,
    this.holdForMenu = true,
    this.onActions,
  });

  BubbleGroup? _photoGroup(int i) {
    final outer = group;
    if (outer == null) return null;
    return BubbleGroup(
      first: i == 0 ? outer.first : !ChatFiles.isPhotoReference(files[i - 1]),
      last: i == files.length - 1
          ? outer.last
          : !ChatFiles.isPhotoReference(files[i + 1]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final progress = uploaded;
    if (progress == null) return _attachments(context, null);
    return ValueListenableBuilder(
      valueListenable: progress,
      builder: (context, completed, _) => _attachments(context, completed),
    );
  }

  Widget _attachments(BuildContext context, int? completed) {
    final s = S.of(context);
    ChatTransfer? transfer(int index) =>
        completed == index ? uploaded?.transfer : null;
    String? label(int index) {
      if (completed == null) return null;
      if (completed == files.length) {
        return index == files.length - 1 ? s.chatSending : null;
      }
      return index == completed
          ? s.chatUploading(index + 1, files.length)
          : null;
    }

    return Column(
      crossAxisAlignment: right && !alignLeft
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        for (final (i, file) in files.whereType<Map>().indexed)
          Padding(
            padding: EdgeInsets.only(
              top: i == 0
                  ? 0
                  : group == null
                  ? 5
                  : ChatBubbleFrame.gap,
            ),
            child: ChatFiles.isPhotoReference(file)
                ? _ChatPhoto(
                    key: ValueKey((i, file['key'])),
                    media: media,
                    object: file['key'],
                    bytes: file['size'] is int ? file['size'] : null,
                    transfer: transfer(i),
                    upload: label(i),
                    name: '${file['name']}',
                    shape: ChatFiles.shapeIn(file),
                    right: right,
                    tailRight: right && !alignLeft,
                    group: _photoGroup(i),
                    caption: identical(file, files.last) ? caption : '',
                    onQuote: onQuote,
                    at: at,
                    stamp: stamp && identical(file, files.last),
                    onActions: onActions,
                    holdForMenu: holdForMenu,
                  )
                : file['key'] is String &&
                      '${file['mime']}'.startsWith('video/')
                ? ChatVideo(
                    key: ValueKey((i, file['key'], media)),
                    name: '${file['name']}',
                    upload: transfer(i),
                    label: label(i),
                    read: () => media.video(
                      file['key'],
                      file['size'] is int ? file['size'] : null,
                    ),
                    download: () => media.download(file['key']),
                    idle: _FileLabel(
                      upload: label(i),
                      name: '${file['name']}',
                      icon: onDesktop
                          ? Icons.insert_drive_file_outlined
                          : Icons.play_circle_outline,
                    ),
                  )
                : _FileLabel(
                    upload: label(i),
                    name: '${file['name']}',
                    icon: '${file['mime']}'.startsWith('image/')
                        ? Icons.image_outlined
                        : Icons.insert_drive_file_outlined,
                  ),
          ),
      ],
    );
  }
}

class _UploadIndicator extends StatelessWidget {
  final String label;
  final Color color;

  const _UploadIndicator(this.label, this.color);

  @override
  Widget build(BuildContext context) => MediaQuery.disableAnimationsOf(context)
      ? Icon(
          Icons.cloud_upload_outlined,
          size: 16,
          color: color,
          semanticLabel: label,
        )
      : SizedBox.square(
          dimension: 16,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: color,
            semanticsLabel: label,
          ),
        );
}

class _FileLabel extends StatelessWidget {
  final String name;
  final IconData icon;
  final String? upload;

  const _FileLabel({required this.name, required this.icon, this.upload});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (upload case final label?)
          _UploadIndicator(label, p.muted)
        else
          Icon(icon, size: 16, color: p.muted),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.text, fontSize: 13.5),
          ),
        ),
      ],
    );
  }
}

class _ChatPhoto extends StatefulWidget {
  final ChatBubbleMedia media;
  final String object;
  final int? bytes;
  final ChatTransfer? transfer;
  final String? upload;
  final String name;
  final ChatFileShape? shape;
  final bool tailRight;
  final BubbleGroup? group;
  final bool right;
  final String caption;
  final ValueChanged<String>? onQuote;
  final DateTime? at;
  final bool stamp;
  final ValueChanged<MessageTap>? onActions;
  final bool holdForMenu;

  const _ChatPhoto({
    super.key,
    required this.media,
    required this.object,
    required this.bytes,
    required this.transfer,
    required this.upload,
    required this.name,
    required this.shape,
    required this.tailRight,
    required this.group,
    required this.right,
    required this.caption,
    this.onQuote,
    required this.at,
    required this.stamp,
    required this.holdForMenu,
    this.onActions,
  });

  @override
  State<_ChatPhoto> createState() => _ChatPhotoState();
}

class _ChatPhotoState extends State<_ChatPhoto> {
  late Future<ChatPhoto> _photo = widget.media.load(
    widget.object,
    bytes: widget.bytes,
  );

  void _retry() => setState(() {
    _photo = widget.media.load(
      widget.object,
      refresh: true,
      bytes: widget.bytes,
    );
  });

  @override
  void didUpdateWidget(_ChatPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.media != widget.media || oldWidget.object != widget.object) {
      _photo = widget.media.load(widget.object, bytes: widget.bytes);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final caption = widget.caption;
    final media = widget.media;
    final object = widget.object;
    final bytes = widget.bytes;
    final hasCaption = caption.trim().isNotEmpty;
    final at = widget.at;
    final time = widget.stamp && at != null ? _time(context, at) : null;
    final screen = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);

    return LayoutBuilder(
      builder: (context, box) {
        final bounds = box.loosen().enforce(
          BoxConstraints(
            maxWidth: (screen.width * 0.72).clamp(0.0, 320.0),
            maxHeight: (screen.height * 0.6).clamp(0.0, 440.0),
          ),
        );
        return FutureBuilder(
          key: ValueKey(_photo),
          future: _photo,
          initialData: widget.media.known(widget.object),
          builder: (context, snapshot) {
            final photo = snapshot.hasError ? null : snapshot.data;
            final transfer =
                widget.transfer ??
                (snapshot.connectionState == ConnectionState.waiting
                    ? widget.media.download(object)
                    : null);
            final shape = widget.shape;
            final ratio = shape == null
                ? photo?.size.aspectRatio
                : shape.width / shape.height;
            // Hold the final frame while the download and decode finish.
            // Match the portrait and landscape limits of an Instagram post.
            final size = ratio == null
                ? null
                : bounds.constrainSizeAndAttemptToPreserveAspectRatio(
                    Size(
                      bounds.maxWidth,
                      bounds.maxWidth / ratio.clamp(.75, 1.91),
                    ),
                  );
            final width = size?.width ?? bounds.constrainWidth(180);
            final overlayStamp = size != null && !hasCaption;
            final stamp = time == null
                ? null
                : SelectionContainer.disabled(
                    child: Text(
                      time,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: overlayStamp ? Colors.white : p.muted,
                        fontSize: 11.5,
                      ),
                    ),
                  );
            final fallback = Center(
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: _FileLabel(
                  name: widget.name,
                  icon: snapshot.error is ChatTransferCancelled
                      ? Icons.download_rounded
                      : Icons.broken_image_outlined,
                ),
              ),
            );
            final loading = transfer != null
                ? const SizedBox.shrink()
                : size == null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: _FileLabel(
                        name: widget.name,
                        icon: Icons.image_outlined,
                      ),
                    ),
                  )
                : Center(child: Icon(Icons.image_outlined, color: p.faint));
            final thumbnail = photo == null || size == null
                ? null
                : _thumbnail(photo, size, dpr);
            final preview = thumbnail != null
                ? InkWell(
                    onTap: () => showPhotoViewer(
                      context,
                      image: () async =>
                          (await media.load(object, bytes: bytes)).image,
                      loading: () =>
                          ChatTransferOverlay.viewer(media.download(object)),
                      preview: thumbnail,
                      name: widget.name,
                      caption: caption,
                      time: at == null ? null : chatTimeLabel(context, at),
                    ),
                    child: Image(
                      image: thumbnail,
                      semanticLabel: widget.name,
                      fit: BoxFit.cover,
                      frameBuilder: (context, child, frame, synchronous) =>
                          frame == null ? loading : child,
                      errorBuilder: (_, _, _) =>
                          InkWell(onTap: _retry, child: fallback),
                    ),
                  )
                : snapshot.hasError
                ? Tooltip(
                    message: MaterialLocalizations.of(
                      context,
                    ).refreshIndicatorSemanticLabel,
                    child: InkWell(onTap: _retry, child: fallback),
                  )
                : loading;

            // The user's own in their bubble's surface, an agent's among
            // its cards.
            final onActions = widget.onActions;
            final group = widget.group;
            final radius = group == null
                ? BorderRadius.circular(16)
                : BorderRadius.zero;
            final inset = group == null
                ? EdgeInsets.zero
                : ChatBubbleFrame.inset(widget.tailRight);
            final card = SurfaceBox(
              surface: widget.right ? Surface.bubble : Surface.chatCards,
              radius: radius,
              colour: p.panelHi,
              rim: group == null ? BorderSide(color: p.border) : null,
              child: Material(
                color: Colors.transparent,
                borderRadius: radius,
                clipBehavior: group == null ? Clip.antiAlias : Clip.none,
                child: SizedBox(
                  width: width,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SelectionContainer.disabled(
                        child: SizedBox(
                          height: size?.height ?? (transfer == null ? 48 : 128),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              preview,
                              if (transfer != null)
                                Padding(
                                  padding: inset,
                                  child: ChatTransferOverlay(
                                    transfer,
                                    label: widget.upload,
                                  ),
                                )
                              else if (widget.upload case final label?)
                                _photoLabel(
                                  Alignment.topLeft,
                                  inset,
                                  _UploadIndicator(label, Colors.white),
                                ),
                              if (overlayStamp && stamp != null)
                                _photoLabel(
                                  Alignment.bottomRight,
                                  inset,
                                  stamp,
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (hasCaption || (!overlayStamp && stamp != null))
                        Padding(
                          padding:
                              const EdgeInsets.fromLTRB(10, 7, 10, 6) + inset,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (hasCaption)
                                _MessageWords(
                                  text: caption,
                                  onQuote: widget.onQuote,
                                ),
                              if (stamp != null)
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: stamp,
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
            final message = onActions == null
                ? card
                : _MessageActions(
                    onActions: onActions,
                    holdForMenu: widget.holdForMenu,
                    child: card,
                  );
            return group == null
                ? message
                : ChatBubbleFrame(
                    group: group,
                    right: widget.tailRight,
                    rim: p.border,
                    child: message,
                  );
          },
        );
      },
    );
  }

  Widget _photoLabel(Alignment alignment, EdgeInsets inset, Widget child) =>
      IgnorePointer(
        child: Padding(
          padding: const EdgeInsets.all(6) + inset,
          child: Align(
            alignment: alignment,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                child: child,
              ),
            ),
          ),
        ),
      );

  ImageProvider _thumbnail(ChatPhoto photo, Size frame, double dpr) {
    // Decode at the scale of the visible crop while retaining the whole
    // thumbnail for the full-screen viewer's loading state.
    final visible = applyBoxFit(BoxFit.cover, photo.size, frame).source;
    final scale = visible.isEmpty ? 0.0 : frame.width * dpr / visible.width;
    return ResizeImage(
      photo.image,
      width: (photo.size.width * scale).ceil().clamp(1, 4096),
      height: (photo.size.height * scale).ceil().clamp(1, 4096),
      policy: ResizeImagePolicy.fit,
    );
  }
}

/// Completed and streaming agent messages share the same left-hand bubble.
class IncomingChatBubble extends StatelessWidget {
  final Widget? footer;
  final BubbleGroup group;
  final ChatBubbleMedia media;
  final String text;
  final Object? files;
  final DateTime? at;
  final ValueChanged<MessageTap>? onActions;

  const IncomingChatBubble({
    super.key,
    this.footer,
    this.group = const BubbleGroup(),
    required this.media,
    required this.text,
    this.files,
    this.at,
    this.onActions,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final at = this.at;
    final stamp = at == null
        ? null
        : SelectionContainer.disabled(
            child: Text(
              _time(context, at),
              style: TextStyle(color: p.faint, fontSize: 11.5),
            ),
          );
    final files = this.files;
    final actions = onActions;
    final bubble = SurfaceBox(
      frame: (child, fill) => ChatBubbleFrame(
        group: group,
        right: false,
        fill: fill,
        child: actions == null
            ? child
            : _MessageActions(onActions: actions, child: child),
      ),
      surface: Surface.chatCards,
      colour: p.panel,
      child: Padding(
        padding:
            const EdgeInsets.fromLTRB(13, 9, 12, 10) +
            ChatBubbleFrame.inset(false),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (files is List && files.isNotEmpty) ...[
              ChatAttachments(media: media, files: files),
              if (text.isNotEmpty) const SizedBox(height: 4),
            ],
            if (text.isNotEmpty)
              _MessageWords(text: text, stamp: stamp)
            else
              ?stamp,
            ?footer,
          ],
        ),
      ),
    );
    return FractionallySizedBox(
      alignment: Alignment.centerLeft,
      widthFactor: 0.94,
      child: Align(alignment: Alignment.centerLeft, child: bubble),
    );
  }
}

/// In the user's bubble: when the words were said, and a
/// tick once they are with the agent — two once it has answered, as a
/// messenger marks a message read. Kept out of a selection.
class _Sent extends StatelessWidget {
  final DateTime? at;
  final bool read;
  final bool pending;

  /// "edited" ahead of the time, as a messenger says it.
  final bool edited;

  const _Sent({
    required this.at,
    required this.read,
    this.pending = false,
    this.edited = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    final style = TextStyle(color: p.faint, fontSize: 11);
    final at = this.at;
    return SelectionContainer.disabled(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (edited) ...[
            Flexible(child: Text(S.of(context).chatEdited, style: style)),
            if (at != null) const SizedBox(width: 4),
          ],
          if (at != null) ...[
            Flexible(child: Text(_time(context, at), style: style)),
            const SizedBox(width: 3),
            if (pending)
              const SizedBox(width: 14)
            else
              Icon(
                read ? Icons.done_all_rounded : Icons.done_rounded,
                size: 14,
                color: p.faint,
              ),
          ],
        ],
      ),
    );
  }
}
