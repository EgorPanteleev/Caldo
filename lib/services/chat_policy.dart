import '../models/agent_catalog.dart';

typedef ChatOptions = ({bool rules, bool allowSets, bool roles});

/// Choices made before the catalogs arrive. A role's opening and inherited
/// manual rules must come from the server, even after an offline restart.
class ChatPolicy {
  final Set<String> roles;
  final Set<String> ruleNames;
  final Set<String> allowSets;
  final bool takesPrompt;

  ChatPolicy({
    required this.roles,
    required this.ruleNames,
    required this.allowSets,
    required this.takesPrompt,
  });

  bool get needsRules => ruleNames.isNotEmpty || roles.isNotEmpty;
  bool get needsOptions => needsRules || allowSets.isNotEmpty;

  bool ready(ChatOptions options) =>
      (!needsRules || options.rules) &&
      (roles.isEmpty || options.roles) &&
      (allowSets.isEmpty || options.allowSets);

  List<AgentRule> pickRules(List<AgentRule> catalog) => [
    for (final rule in catalog)
      if (ruleNames.contains(rule.name.trim())) rule,
  ];

  List<String> pickRoles(List<AgentRole> catalog) => [
    for (final role in catalog)
      if (roles.contains(role.id)) role.id,
  ];

  List<String> pickSets(List<AllowSet> catalog) => [
    for (final set in catalog)
      if (allowSets.contains(set.id)) set.id,
  ];

  Map<String, Object?> toJson() => {
    'roles': roles.toList(),
    'rules': ruleNames.toList(),
    'sets': allowSets.toList(),
    'prompt': takesPrompt,
  };

  factory ChatPolicy.fromJson(Map row) => ChatPolicy(
    roles: Set<String>.from(row['roles'] as List),
    ruleNames: Set<String>.from(row['rules'] as List),
    allowSets: Set<String>.from(row['sets'] as List),
    takesPrompt: row['prompt'] == true,
  );
}
