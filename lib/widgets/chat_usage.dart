import 'package:caldo_worker/caldo_chat.dart' show ChatUsage, UsageLimit;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/strings.dart';
import '../theme/app_theme.dart';
import '../utils/dates.dart';
import 'date_time_pickers.dart';
import 'popups.dart';

/// One line under a chat's head: how full its context is, the account's
/// limits, what the chat has cost. A tap opens the whole of it
/// ([showChatUsage]). The context it is told at every start, [start]
/// tokens, only past [big]: it is then too much (asked 2026-11-29: "the
/// app should suggest me to brief it if it's too big").
class ChatUsageStrip extends StatelessWidget {
  final ChatUsage usage;
  final VoidCallback onTap;
  final int start;
  final int big;
  final Color? hoverColor;

  const ChatUsageStrip({
    super.key,
    required this.usage,
    required this.onTap,
    this.start = 0,
    this.big = 0,
    this.hoverColor,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final filled = usage.filled;
    final parts = <InlineSpan>[];
    void part(String text, {Color? colour}) {
      if (parts.isNotEmpty) parts.add(const TextSpan(text: '  ·  '));
      parts.add(
        TextSpan(
          text: text,
          style: colour == null ? null : TextStyle(color: colour),
        ),
      );
    }

    if (filled != null) {
      part(s.usageContextShort(_percent(filled)), colour: _near(p, filled));
    } else if (usage.context case final context?) {
      part(s.usageContextShort(_tokens(context)));
    }
    for (final limit in usage.limits) {
      part(
        '${_limitShort(s, limit)} ${_percent(limit.usedNow)}',
        colour: _near(p, limit.usedNow),
      );
    }
    if (usage.cost case final cost? when cost > 0) part(_dollars(cost));
    if (big > 0 && start > big) {
      part(s.usageStartShort('≈${_tokens(start)}'), colour: p.text);
    }
    if (parts.isEmpty) part(s.usageTurns(usage.turns));
    return InkWell(
      onTap: onTap,
      hoverColor: hoverColor,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 9, 12, 9),
        child: Row(
          children: [
            if (filled != null) ...[
              SizedBox(width: 28, child: _Meter(filled, height: 3)),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Text.rich(
                TextSpan(children: parts),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: p.muted,
                  fontSize: 12,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: p.faint),
          ],
        ),
      ),
    );
  }
}

/// A chat's figures in the list, so one can be read without opening it,
/// running or stopped: how full its context is and what it cost. The
/// account's limits are not the chat's own, and are left to the strip.
class ChatUsageBrief extends StatelessWidget {
  final ChatUsage? usage;

  const ChatUsageBrief({super.key, required this.usage});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final usage = this.usage ?? const ChatUsage();
    final filled = usage.filled;
    final context_ = usage.context;
    final cost = usage.cost;
    final text = [
      if (filled != null)
        s.usageContextShort(_percent(filled))
      else if (context_ != null)
        s.usageContextShort(_tokens(context_)),
      if (cost != null && cost > 0) _dollars(cost),
      if (usage.turns > 0) s.usageTurns(usage.turns),
    ].join('  ·  ');
    return Row(
      children: [
        if (filled != null) ...[
          SizedBox(width: 36, child: _Meter(filled, height: 4)),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Text(
            // Reserve a line at the current text scale before usage arrives.
            text.isEmpty ? ' ' : text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: filled == null ? p.faint : _near(p, filled) ?? p.faint,
              fontSize: 12,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

/// The whole of a chat's figures, kept up while open. With an [anchor], the popup
/// grows from the chat's usage island.
/// [read] is asked again whenever [changes] says so.
/// [account] names the account the limits are of. [start] tells how many
/// tokens it is told at every start; past [big], [onContext] opens what
/// it is told, to shorten it.
Future<void> showChatUsage(
  BuildContext context, {
  Rect? anchor,
  bool matchAnchorRadius = false,
  required Listenable changes,
  required ChatUsage? Function() read,
  String? Function()? account,
  int Function()? start,
  int big = 0,
  VoidCallback? onContext,
}) {
  final content = ListenableBuilder(
    listenable: changes,
    builder: (context, _) => _UsageDetails(
      usage: read() ?? const ChatUsage(),
      account: account?.call(),
      start: start?.call() ?? 0,
      big: big,
      onContext: onContext,
    ),
  );
  if (anchor != null) {
    return showIslandPopup<void>(
      context: context,
      anchor: anchor,
      matchAnchorRadius: matchAnchorRadius,
      child: content,
    );
  }
  return showAppSheet<void>(
    context,
    maxHeight: MediaQuery.sizeOf(context).height * 0.8,
    child: content,
  );
}

class _UsageDetails extends StatelessWidget {
  final ChatUsage usage;
  final String? account;
  final int start;
  final int big;
  final VoidCallback? onContext;

  const _UsageDetails({
    required this.usage,
    this.account,
    this.start = 0,
    this.big = 0,
    this.onContext,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    final h24 = MediaQuery.alwaysUse24HourFormatOf(context);
    final filled = usage.filled;
    final context_ = usage.context;
    final heading = TextStyle(
      color: p.faint,
      fontSize: 12,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.6,
    );
    Widget head(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 8),
      child: Text(text.toUpperCase(), style: heading),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
            child: Text(
              s.usageTitle,
              style: TextStyle(
                color: p.text,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (context_ != null) ...[
            head(s.usageContext),
            _Gauge(
              name: usage.window == null
                  ? s.usageTokensOnly(_tokens(context_))
                  : s.usageOf(_tokens(context_), _tokens(usage.window!)),
              figure: filled == null ? null : _percent(filled),
              share: filled,
            ),
          ],
          if (start > 0) ...[
            if (context_ == null) head(s.usageContext),
            _Figure(s.usageStart, '≈${_tokens(start)}'),
            if (big > 0 && start > big) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 2, 24, 0),
                child: Text(
                  s.contextBig,
                  style: TextStyle(color: p.text, fontSize: 13),
                ),
              ),
              if (onContext case final open?)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      onPressed: () {
                        Navigator.of(context).pop();
                        open();
                      },
                      child: Text(s.chatContext),
                    ),
                  ),
                ),
            ],
          ],
          if (usage.limits.isNotEmpty) ...[
            head(s.usageLimits),
            if (account case final account?) _Figure(s.chatAccount, account),
            for (final limit in usage.limits) _limitGauge(s, limit, h24),
            if (usage.limited case 'allowed_warning' || 'rejected')
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 2, 24, 0),
                child: Text(
                  usage.limited == 'rejected'
                      ? s.usageLimitReached
                      : s.usageLimitNear,
                  style: TextStyle(
                    color: usage.limited == 'rejected'
                        ? AppColors.danger
                        : p.text,
                    fontSize: 13,
                  ),
                ),
              ),
          ],
          head(s.usageThisChat),
          if (usage.model case final model?) _Figure(s.chatModel, model),
          _Figure(s.usageTurnsName, '${usage.turns}'),
          if (usage.working > Duration.zero)
            _Figure(s.usageWorking, _span(s, usage.working)),
          if (usage.tokens > 0) ...[
            _Figure(s.usageInput, _tokens(usage.input)),
            _Figure(s.usageOutput, _tokens(usage.output)),
            if (usage.cacheRead > 0)
              _Figure(s.usageCacheRead, _tokens(usage.cacheRead)),
            if (usage.cacheWrite > 0)
              _Figure(s.usageCacheWrite, _tokens(usage.cacheWrite)),
          ],
          if (usage.cost case final cost?) _Figure(s.usageCost, _dollars(cost)),
          if (usage.limitsAt case final at?)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
              child: Text(
                s.usageAsOf(_when(at, h24)),
                style: TextStyle(color: p.faint, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }
}

/// One limit as a gauge: used now — nothing, once its window has started
/// again since it was heard — and when it starts again.
Widget _limitGauge(
  S s,
  UsageLimit limit,
  bool h24, {
  EdgeInsets padding = _Gauge.inSheet,
}) => _Gauge(
  name: _limitName(s, limit),
  figure: _percent(limit.usedNow),
  share: limit.usedNow,
  under: limit.passed
      ? s.usageResetSince
      : limit.resets == null
      ? null
      : s.usageResets(_when(limit.resets!.toLocal(), h24)),
  padding: padding,
);

/// An account's limits, a gauge each: in the list of accounts.
class AccountLimits extends StatelessWidget {
  final ChatUsage usage;

  const AccountLimits({super.key, required this.usage});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final h24 = MediaQuery.alwaysUse24HourFormatOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final limit in usage.limits)
          _limitGauge(
            s,
            limit,
            h24,
            padding: const EdgeInsets.symmetric(vertical: 5),
          ),
      ],
    );
  }
}

/// What a chat has spent, as its profile shows it: its context and the
/// account's limits as gauges, then its cost. The rest is in its sheet.
class ChatUsageGauges extends StatelessWidget {
  final ChatUsage usage;

  const ChatUsageGauges({super.key, required this.usage});

  static const _padding = EdgeInsets.fromLTRB(16, 6, 16, 6);

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final h24 = MediaQuery.alwaysUse24HourFormatOf(context);
    final filled = usage.filled;
    final context_ = usage.context;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (context_ != null)
            _Gauge(
              name: s.usageContext,
              figure: filled == null ? _tokens(context_) : _percent(filled),
              share: filled,
              padding: _padding,
            ),
          for (final limit in usage.limits)
            _limitGauge(s, limit, h24, padding: _padding),
          if (usage.cost case final cost?)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
              child: _Figure.bare(s.usageCost, _dollars(cost)),
            ),
        ],
      ),
    );
  }
}

/// "5h 65% · Week 6%": an account's limits in a line, to choose it by.
String limitsLine(S s, ChatUsage usage) => [
  for (final limit in usage.limits)
    '${_limitShort(s, limit)} ${_percent(limit.usedNow)}',
].join(' · ');

/// The limit used up in [usage] that stopped a chat: the one resetting
/// at [resets], when its worker said, or else the last to reset.
UsageLimit? _spentLimit(ChatUsage? usage, DateTime? resets) {
  UsageLimit? which;
  for (final limit in usage?.limits ?? const <UsageLimit>[]) {
    if (limit.used < 0.999) continue;
    final at = limit.resets;
    if (resets != null &&
        at != null &&
        at.difference(resets).abs() < const Duration(minutes: 2)) {
      return limit;
    }
    if (which == null || (at != null && at.isAfter(which.resets ?? at))) {
      which = limit;
    }
  }
  return which;
}

/// When the limit that stopped a chat resets: [resets], its worker's
/// word, or else the spent limit's in [usage]; null if nothing is known.
DateTime? limitLifts(ChatUsage? usage, {DateTime? resets}) =>
    resets ?? _spentLimit(usage, resets)?.resets;

/// How long the window of the limit that stopped a chat is, if known:
/// the spent limit's in [usage], if it resets when [resets] says.
Duration? limitSpan(ChatUsage? usage, {DateTime? resets}) {
  final which = _spentLimit(usage, resets);
  final at = which?.resets, minutes = which?.span;
  if (minutes == null) return null;
  if (resets != null &&
      (at == null ||
          at.difference(resets).abs() >= const Duration(minutes: 2))) {
    return null;
  }
  return Duration(minutes: minutes);
}

/// What stopped a chat at the account's limit, in brief: "5-hour limit ·
/// resets 14:05", or that the limit has reset since; null if nothing is
/// known. [resets] is when its worker said the limit lifts.
String? limitBrief(BuildContext context, ChatUsage? usage, {DateTime? resets}) {
  final s = S.of(context);
  final which = _spentLimit(usage, resets);
  final at = resets ?? which?.resets;
  if (at != null && !at.isAfter(DateTime.now())) return s.chatLimitLifted;
  final time = at == null
      ? null
      : _when(at, MediaQuery.alwaysUse24HourFormatOf(context));
  final name = which == null ? null : _limitName(s, which);
  return switch ((name, time)) {
    (final name?, final time?) => s.chatLimitResets(name, time),
    (null, final time?) => s.usageResets(time),
    (final name?, null) => name,
    _ => null,
  };
}

/// When [usage]'s limits were heard, if long enough ago to say.
String? limitsAge(BuildContext context, ChatUsage usage) {
  final at = usage.limitsAt;
  if (at == null || DateTime.now().difference(at).inMinutes < 10) return null;
  return S
      .of(context)
      .usageAsOf(_when(at, MediaQuery.alwaysUse24HourFormatOf(context)));
}

/// A share of something: its name and figure on a line, a bar under it,
/// and a word under that.
class _Gauge extends StatelessWidget {
  final String name;
  final String? figure;
  final double? share;
  final String? under;
  final EdgeInsets padding;

  static const inSheet = EdgeInsets.fromLTRB(24, 4, 24, 8);

  const _Gauge({
    required this.name,
    required this.figure,
    required this.share,
    this.under,
    this.padding = inSheet,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  name,
                  style: TextStyle(color: p.text, fontSize: 14),
                ),
              ),
              if (figure != null)
                Text(
                  figure!,
                  style: TextStyle(
                    color: _lit(p, share ?? 0),
                    fontSize: 14,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
            ],
          ),
          if (share != null) ...[
            const SizedBox(height: 7),
            _Meter(share!, height: 5),
          ],
          if (under != null) ...[
            const SizedBox(height: 5),
            Text(under!, style: TextStyle(color: p.faint, fontSize: 12)),
          ],
        ],
      ),
    );
  }
}

/// One figure: its name on the left, the figure on the right.
class _Figure extends StatelessWidget {
  final String name;
  final String value;

  final EdgeInsets padding;

  const _Figure(this.name, this.value)
    : padding = const EdgeInsets.fromLTRB(24, 5, 24, 5);

  /// Without the sheet's margins, for a panel that has its own.
  const _Figure.bare(this.name, this.value)
    : padding = const EdgeInsets.symmetric(vertical: 5);

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return Padding(
      padding: padding,
      // Both loose, pushed apart: the figure at the right edge, and a long
      // name or figure each cut at half the row, not run off it.
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: p.muted, fontSize: 14),
            ),
          ),
          const SizedBox(width: 16),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: p.text,
                fontSize: 14,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A thin bar filled by [share]: grey, brighter from 80%, red at the end.
class _Meter extends StatelessWidget {
  final double share;
  final double height;

  const _Meter(this.share, {required this.height});

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: SizedBox(
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // A track in the text's colour, faint: the panel's own grey
            // was lost on a card of the same grey.
            ColoredBox(color: p.text.withValues(alpha: 0.12)),
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: share.clamp(0.0, 1.0),
              child: ColoredBox(color: _fill(p, share)),
            ),
          ],
        ),
      ),
    );
  }
}

/// A share at its end in red. Near it (80%), only brighter, in [_lit]:
/// red at 83% read as an alarm.
Color? _warn(double share) => share >= 0.95 ? AppColors.danger : null;

Color _lit(AppPalette p, double share) =>
    _warn(share) ?? (share >= 0.8 ? p.text : p.muted);

/// A meter's fill, brightening as it fills, full white at 80%, red at its
/// end.
Color _fill(AppPalette p, double share) =>
    _warn(share) ?? Color.lerp(p.faint, p.text, (share / 0.8).clamp(0.0, 1.0))!;

/// In the strip: [_lit], or nothing for the strip's own grey.
Color? _near(AppPalette p, double share) =>
    share >= 0.8 ? _lit(p, share) : null;

String _percent(double share) => '${(share * 100).round()}%';

/// "61K", "1.2M": tokens to the nearest figure that reads at a glance.
String _tokens(int n) => NumberFormat.compact().format(n);

String _dollars(double cost) => cost > 0 && cost < 0.01
    ? '<\$0.01'
    : '\$${cost.toStringAsFixed(cost < 100 ? 2 : 0)}';

String _span(S s, Duration d) {
  if (d.inMinutes < 1) return s.usageSeconds(d.inSeconds);
  if (d.inHours < 1) return s.usageMinutes(d.inMinutes);
  return s.usageHours(d.inHours, d.inMinutes % 60);
}

/// A time today alone; another day's with its day.
String _when(DateTime at, bool h24) {
  final time = Dates.time(at, h24: h24);
  final now = DateTime.now();
  return DateUtils.isSameDay(at, now) ? time : '${Dates.day(at)} $time';
}

String _limitName(S s, UsageLimit limit) {
  final span = limit.span;
  final name = span == 300
      ? s.usageFiveHours
      : span == 7 * 24 * 60
      ? s.usageWeekly
      : span != null && span % (24 * 60) == 0
      ? s.usageDays(span ~/ (24 * 60))
      : span != null && span % 60 == 0
      ? s.usageHoursLimit(span ~/ 60)
      : limit.name.replaceAll('_', ' ');
  final only = limit.only;
  return only == null ? name : '$name · ${_capital(only)}';
}

String _limitShort(S s, UsageLimit limit) {
  final span = limit.span;
  final name = span == 7 * 24 * 60
      ? s.usageWeekShort
      : span != null && span % 60 == 0 && span < 24 * 60
      ? '${span ~/ 60}h'
      : span != null && span % (24 * 60) == 0
      ? '${span ~/ (24 * 60)}d'
      : limit.name.replaceAll('_', ' ');
  final only = limit.only;
  return only == null ? name : '$name ${_capital(only)}';
}

String _capital(String word) =>
    word.isEmpty ? word : word[0].toUpperCase() + word.substring(1);
