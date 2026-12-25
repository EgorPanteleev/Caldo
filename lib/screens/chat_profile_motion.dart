part of 'chat_screen.dart';

/// The profile opens from either island. Its identity always travels from
/// the middle one, above the growing clip, even when the gear was tapped.
enum _ProfilePart {
  logo,
  title,
  info;

  Widget link(Chat chat, Widget child, {bool profile = false}) {
    if (onDesktop) return child;
    return Hero(
      tag: (chat.id, this),
      createRectTween: (begin, end) => _ProfileBounds(
        begin: begin,
        end: end,
        opening: profile,
        logo: this == logo,
      ),
      flightShuttleBuilder: !profile
          ? null
          : (context, animation, direction, from, to) {
              if (this == logo) {
                return AnimatedBuilder(
                  animation: animation,
                  builder: (context, _) =>
                      ChatLogo(chat: chat, size: 36 + 52 * animation.value),
                );
              }
              final opening = direction == HeroFlightDirection.push;
              return _movingText(
                animation,
                opening ? from : to,
                opening ? to : from,
              );
            },
      child: child,
    );
  }

  /// Keep the island's ellipsis and the field's line breaks fixed. Scale
  /// each layout as a whole and trade them while the text is moving.
  Widget _movingText(
    Animation<double> animation,
    BuildContext island,
    BuildContext profile,
  ) {
    Widget layer(BuildContext hero, Animation<double> opacity) {
      final box = hero.findRenderObject()! as RenderBox;
      return FadeTransition(
        opacity: opacity,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox.fromSize(
            size: box.size,
            child: (hero.widget as Hero).child,
          ),
        ),
      );
    }

    // Finish fading the short line before the wrapped one appears.
    const handoff = 0.35;
    const out = Interval(0, handoff, curve: Curves.easeIn);
    const enter = Interval(handoff, 0.9, curve: Curves.easeOut);
    return ExcludeFocus(
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          fit: StackFit.expand,
          children: [
            layer(
              island,
              ReverseAnimation(animation.drive(CurveTween(curve: out))),
            ),
            layer(profile, animation.drive(CurveTween(curve: enter))),
          ],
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
    if (!logo) return Rect.lerp(a, b, Curves.decelerate.transform(progress))!;
    final rect = Rect.lerp(a, b, progress)!;
    final path = Rect.lerp(a, b, progress * progress)!;
    return rect.shift(Offset(path.center.dx - rect.center.dx, 0));
  }
}
