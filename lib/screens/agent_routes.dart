import 'dart:async';

import 'package:flutter/material.dart';

import 'package:caldo_worker/models/task.dart';
import '../services/agents.dart';
import 'chat_screen.dart';
import 'new_chat_screen.dart';

Future<void> openChat(BuildContext context, String chat) =>
    Navigator.of(context).push(AgentChatRoute(chat));

/// Drives the chat's page slide with the finger until release.
class AgentChatRoute extends MaterialPageRoute<void> {
  final String chat;

  /// A conversation selected directly from the wide Agents list.
  final bool paneRoot;

  AgentChatRoute(
    this.chat, {
    List<Attachment> files = const [],
    this.paneRoot = false,
  }) : super(
         builder: (_) =>
             ChatScreen(chat: chat, files: files, paneRoot: paneRoot),
       );

  @override
  Duration get transitionDuration =>
      paneRoot ? Duration.zero : super.transitionDuration;

  NavigatorState? _swipeNavigator;

  // Keep the covered page in place so the swipe reveals it without a jump.
  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) => false;

  bool startSwipe() {
    final nav = navigator!;
    if (!isCurrent || nav.userGestureInProgress || !popGestureEnabled) {
      return false;
    }
    _swipeNavigator = nav;
    nav.didStartUserGesture();
    return true;
  }

  void updateSwipe(double fraction) {
    if (isCurrent) controller!.value = 1 - fraction.clamp(0.0, 1.0);
  }

  void endSwipe({required bool commit}) {
    final nav = _swipeNavigator!;
    final slide = controller!;
    if (isCurrent &&
        commit &&
        !willHandlePopInternally &&
        popDisposition == RoutePopDisposition.pop) {
      nav.pop();
    }
    final restoring = isActive;
    final remaining = restoring ? 1 - slide.value : slide.value;
    // Give even a short return time to ease out of the finger's position.
    final duration = Duration(milliseconds: 180 + (120 * remaining).round());
    if (restoring) {
      slide.animateTo(1, duration: duration, curve: Curves.easeInOut);
    } else if (slide.isAnimating) {
      slide.animateBack(0, duration: duration, curve: Curves.easeInOut);
    }
    if (slide.isAnimating) {
      slide.addStatusListener(_swipeSettled);
    } else {
      _swipeSettled(slide.status);
    }
  }

  void _swipeSettled(AnimationStatus status) {
    if (status.isAnimating) return;
    controller!.removeStatusListener(_swipeSettled);
    final nav = _swipeNavigator;
    _swipeNavigator = null;
    nav?.didStopUserGesture();
  }

  @override
  void dispose() {
    final nav = _swipeNavigator;
    if (nav != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (nav.mounted) nav.didStopUserGesture();
      });
    }
    super.dispose();
  }
}

/// The form that sends [tasks] to agents, a chat each; true once they are
/// sent. What a card's swipe, its menu, the form and the picked-out cards'
/// bar all open.
Future<bool> sendToAgents(BuildContext context, List<Task> tasks) async {
  final sent = await Navigator.of(
    context,
  ).push<bool>(MaterialPageRoute(builder: (_) => NewChatScreen(tasks: tasks)));
  return sent ?? false;
}

/// The newest chats whose workers take files, for files made elsewhere in
/// the app to be sent to ([sendToAgent]).
List<Chat> chatsTakingFiles({int most = 6}) {
  final agents = Agents.instance;
  bool takes(Chat c) =>
      agents
          .worker(c.workerId)
          ?.agents
          .where((a) => a.id == c.agent)
          .firstOrNull
          ?.files ??
      false;
  return ([
    ...agents.chats.where(takes),
  ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt))).take(most).toList();
}

/// [files], copies made elsewhere in the app (Debug's recording), opened
/// with [draft] in the existing or newly created chat's composer.
/// A chat's own draft is kept over [draft].
Future<void> sendToAgent(
  BuildContext context,
  String? chat,
  List<Attachment> files, {
  String draft = '',
}) {
  if (chat != null) {
    final words = Agents.instance.draftOf(chat);
    if (words.value.trim().isEmpty) words.value = draft;
  }
  return Navigator.of(context).push(
    chat == null
        ? MaterialPageRoute<void>(
            builder: (_) => NewChatScreen(draft: draft, files: files),
          )
        : AgentChatRoute(chat, files: files),
  );
}
