import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../widgets/popups.dart';
import '../widgets/screen_header.dart';
import '../widgets/surface_places.dart';

/// Keep frequent actions beside the corner menu on Agents and Roles.
class AgentManageHeader extends StatelessWidget {
  final String title;
  final bool menu;
  final bool showBack;
  final List<(IconData, String, VoidCallback)> actions;
  final ({String label, VoidCallback onTap})? add;
  final List<(IconData, String, VoidCallback)> items;

  const AgentManageHeader({
    super.key,
    required this.title,
    this.menu = false,
    this.showBack = false,
    this.actions = const [],
    required this.add,
    required this.items,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      // Allow for the title and the buttons before fitting the label.
      final room = box.maxWidth - (add == null ? 0 : 48) - (showBack ? 32 : 0);
      final compact =
          actions.isNotEmpty ||
          room < 144 + MediaQuery.textScalerOf(context).scale(14) * 9;
      final header = ScreenHeader(
        title: title,
        menu: menu,
        showBack: showBack,
        actions: [
          for (final (icon, label, action) in actions)
            IconButton(
              tooltip: label,
              icon: Icon(icon, color: AppTheme.of(context).muted),
              onPressed: action,
            ),
          _ManageAgents(compact: compact, items: items),
          if (add case final action?)
            IconButton(
              icon: Icon(Icons.add, color: AppTheme.of(context).muted),
              tooltip: action.label,
              onPressed: action.onTap,
            ),
        ],
      );
      // At the minimum desktop pane width (240), four 48pt buttons
      // would leave only 16pt for the title. Keep their full height.
      if (actions.length < 2 || add == null || box.maxWidth >= 288) {
        return header;
      }
      return IconButtonTheme(
        data: IconButtonThemeData(
          style: IconButton.styleFrom(
            visualDensity: const VisualDensity(horizontal: -3),
            padding: const EdgeInsets.symmetric(horizontal: 6),
          ),
        ),
        child: header,
      );
    },
  );
}

class _ManageAgents extends StatelessWidget {
  final bool compact;
  final List<(IconData, String, VoidCallback)> items;

  const _ManageAgents({required this.compact, required this.items});

  Future<void> _open(BuildContext context) async {
    final p = AppTheme.of(context);
    final box = context.findRenderObject()! as RenderBox;
    final overlay = Navigator.of(context).overlay!.context.findRenderObject();
    PopupMenuItem<VoidCallback> item(
      IconData icon,
      String label,
      VoidCallback open,
    ) => PopupMenuItem(
      value: open,
      child: Row(
        children: [
          Icon(icon, size: 20, color: p.muted),
          const SizedBox(width: 12),
          Flexible(
            child: Text(label, style: TextStyle(fontSize: 14, color: p.text)),
          ),
        ],
      ),
    );

    final open = await showCornerMenu<VoidCallback>(
      context: context,
      anchor: box.localToGlobal(Offset.zero, ancestor: overlay) & box.size,
      items: [
        for (final (icon, label, action) in items) item(icon, label, action),
      ],
    );
    if (context.mounted) open?.call();
  }

  @override
  Widget build(BuildContext context) {
    final label = S.of(context).manageAgents;
    final p = AppTheme.of(context);
    if (compact) {
      return IconButton(
        tooltip: label,
        icon: Icon(Icons.more_vert_rounded, color: p.muted),
        onPressed: () => _open(context),
      );
    }
    return TextButton.icon(
      onPressed: () => _open(context),
      iconAlignment: IconAlignment.end,
      icon: Icon(Icons.expand_more_rounded, size: 18, color: p.muted),
      label: Text(label),
    );
  }
}

class ChatSearchHeader extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focus;
  final ValueChanged<String> onChanged;
  final VoidCallback onClose;

  const ChatSearchHeader({
    super.key,
    required this.controller,
    required this.focus,
    required this.onChanged,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = AppTheme.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(4, 12, 12, 8),
      child: Row(
        children: [
          IconButton(
            tooltip: MaterialLocalizations.of(context).backButtonTooltip,
            icon: Icon(Icons.arrow_back, color: p.muted),
            onPressed: onClose,
          ),
          Expanded(
            child: PillSurface(
              surface: Surface.field,
              colour: p.field,
              child: TextField(
                controller: controller,
                focusNode: focus,
                textInputAction: TextInputAction.search,
                onChanged: onChanged,
                style: TextStyle(color: p.text, fontSize: 14.5),
                decoration: InputDecoration(
                  constraints: const BoxConstraints(minHeight: 48),
                  hintText: s.searchChats,
                  hintMaxLines: 1,
                  isDense: true,
                  filled: false,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  suffixIcon: controller.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: s.clear,
                          icon: Icon(Icons.close, color: p.muted, size: 19),
                          onPressed: () {
                            controller.clear();
                            onChanged('');
                            focus.requestFocus();
                          },
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
