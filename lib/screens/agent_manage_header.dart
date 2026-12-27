import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../theme/app_theme.dart';
import '../widgets/popups.dart';
import '../widgets/screen_header.dart';

/// Keep creation one tap away. Give the other destinations labels in the
/// same corner menu on Agents and Roles.
class AgentManageHeader extends StatelessWidget {
  final String title;
  final bool menu;
  final bool showBack;
  final ({String label, VoidCallback onTap})? add;
  final List<(IconData, String, VoidCallback)> items;

  const AgentManageHeader({
    super.key,
    required this.title,
    this.menu = false,
    this.showBack = false,
    required this.add,
    required this.items,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      // Allow for the title and the buttons before fitting the label.
      final room = box.maxWidth - (add == null ? 0 : 48) - (showBack ? 32 : 0);
      final compact =
          room < 144 + MediaQuery.textScalerOf(context).scale(14) * 9;
      return ScreenHeader(
        title: title,
        menu: menu,
        showBack: showBack,
        actions: [
          _ManageAgents(compact: compact, items: items),
          if (add case final action?)
            IconButton(
              icon: Icon(Icons.add, color: AppTheme.of(context).muted),
              tooltip: action.label,
              onPressed: action.onTap,
            ),
        ],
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
        icon: Icon(Icons.tune_rounded, color: p.muted),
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
