part of 'chat_screen.dart';

/// The profile opens from either island. Its identity always travels from
/// the middle one, above the growing clip, even when the gear was tapped.
enum _ProfilePart {
  logo,
  title,
  info;

  Widget link(
    Chat chat,
    Widget child, {
    bool profile = false,
    TextEditingController? editor,
  }) {
    if (onDesktop) return child;
    return Hero(
      tag: (chat.id, this),
      createRectTween: (begin, end) => _ProfileBounds(
        begin: begin,
        end: end,
        opening: profile,
        logo: this == logo,
      ),
      // Keep the editable field and the quick settings gesture on their
      // pages. Only their text belongs in the overlay.
      flightShuttleBuilder: !profile
          ? null
          : (context, animation, direction, from, to) {
              final name = editor?.text.trim();
              return AnimatedBuilder(
                animation: animation,
                builder: (context, _) =>
                    _moving(context, chat, animation.value, name),
              );
            },
      child: child,
    );
  }

  Widget _moving(BuildContext context, Chat chat, double t, String? name) {
    if (this == logo) return ChatLogo(chat: chat, size: 36 + 52 * t);
    final p = AppTheme.of(context);
    final text = Theme.of(context).textTheme;
    if (this == info) {
      final arrow = 16 * (1 - Curves.easeOutCubic.transform(t));
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text.rich(
              chatInfoLine(context, chat),
              textAlign: TextAlign.center,
              maxLines: t < 0.6 ? 1 : null,
              overflow: TextOverflow.ellipsis,
              style: text.bodyMedium!.copyWith(
                color: p.muted,
                fontSize: 12 + 1.5 * t,
              ),
            ),
          ),
          Icon(Icons.expand_more_rounded, size: arrow, color: p.faint),
        ],
      );
    }
    final automatic = name == null || name.isEmpty;
    final label = automatic ? chat.automaticTitle : name;
    final ink = label.isEmpty
        ? Colors.transparent
        : automatic
        ? p.faint
        : p.text;
    return Center(
      child: Text(
        label.isEmpty ? unnamedChatLabel(chat) : label,
        textAlign: TextAlign.center,
        // Wait until the growing field can fit a second line.
        maxLines: t < 0.6 ? 1 : 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle.lerp(text.bodyMedium, text.bodyLarge, t)!.copyWith(
          fontSize: 16 + 6 * t,
          fontWeight: FontWeight.w600,
          color: Color.lerp(p.text, ink, t),
        ),
      ),
    );
  }
}

/// Let both lines drop below the logo before it crosses their path.
/// The destination supplies the tween in either direction.
class _ProfileBounds extends RectTween {
  final bool opening;
  final bool logo;

  _ProfileBounds({
    required super.begin,
    required super.end,
    required this.opening,
    required this.logo,
  });

  @override
  Rect lerp(double t) {
    final a = opening ? begin! : end!;
    final b = opening ? end! : begin!;
    final progress = opening ? t : 1 - t;
    final rect = Rect.lerp(a, b, progress)!;
    final path = Rect.lerp(
      a,
      b,
      logo ? progress * progress : Curves.easeOutCubic.transform(progress),
    )!;
    if (logo) return rect.shift(Offset(path.center.dx - rect.center.dx, 0));
    return Rect.fromLTRB(rect.left, path.top, rect.right, path.bottom);
  }
}
