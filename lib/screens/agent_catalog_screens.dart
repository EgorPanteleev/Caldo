import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/strings.dart';
import 'package:caldo_worker/models/chat_context.dart'
    show bigContext, roughTokens;
import 'package:caldo_worker/models/context_file.dart' show isCaldoProjectInfo;
import '../models/task_list.dart';
import '../models/project_sources.dart';
import '../services/agents.dart';
import '../theme/app_theme.dart';
import '../theme/effects.dart';
import '../utils/dates.dart';
import '../widgets/background_surface.dart';
import '../widgets/chat_usage.dart';
import '../widgets/choice_sheet.dart' show Option;
import '../widgets/colour_selector.dart';
import '../widgets/date_time_pickers.dart';
import '../widgets/desk.dart';
import '../widgets/islands.dart';
import '../widgets/markdown_text.dart';
import '../widgets/popups.dart';
import '../widgets/quick_add_bar.dart' show KeyboardGap;
import '../widgets/screen_header.dart';
import '../widgets/settings_panel.dart';
import '../widgets/surface_places.dart';
import 'agent_chat_widgets.dart';
import 'agent_form_controls.dart';
import 'agent_labels.dart';
import 'agent_manage_header.dart';
import 'agent_routes.dart' show openNewChat;
import 'chat_rows.dart'
    show ChatPanelField, ChatRowGroup, chatOptionNames, chooseChatOptions;
import 'chat_subscriptions.dart';
import 'new_chat_screen.dart';
import 'project_folders.dart';
import 'worker_setup.dart';

part 'agent_accounts.dart';
part 'agent_allow_sets.dart';
part 'agent_allows.dart';
part 'agent_context.dart';
part 'agent_projects.dart';
part 'agent_roles.dart';
part 'agent_rules.dart';
part 'agent_workers.dart';

/// Shared by the Agents menus, empty screens and chat forms.
abstract final class AgentIcons {
  static const projects = IconData(0xe0d7, fontFamily: 'Lucide');
  static const accounts = IconData(0xe462, fontFamily: 'Lucide');
  static const roles = IconData(0xe5d5, fontFamily: 'Lucide');
  static const workers = IconData(0xe153, fontFamily: 'Lucide');
}
