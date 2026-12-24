import 'package:supabase/supabase.dart';

import '../models/agent_catalog.dart';

/// Loads configuration catalogs independently of the chat list and its notifier.
class AgentCatalogSource {
  final SupabaseClient _client;

  AgentCatalogSource(this._client);

  /// Workers also arrive as row patches, so callers retain their wire snapshot.
  Future<List<Map<String, dynamic>>> readWorkerRows() async =>
      _client.from('workers').select().order('name', ascending: true);

  Future<List<AgentAccount>> readAccounts() async {
    try {
      final rows = await _client
          .from('agent_accounts')
          .select()
          .order('main', ascending: false)
          .order('created_at', ascending: true);
      return rows.map(AgentAccount.fromJson).toList();
    } on PostgrestException catch (error) {
      // Only a missing table proves there are no accounts on an older server.
      if (error.code != 'PGRST205' && error.code != '42P01') rethrow;
      return const [];
    }
  }

  Future<List<AgentRule>> readRules() async {
    final rows = await _client
        .from('agent_rules')
        .select()
        .order('name', ascending: true);
    return rows.map(AgentRule.fromJson).toList();
  }

  Future<List<AgentProject>> readProjects() async {
    final rows = await _client.from('agent_projects').select();
    return rows.map(AgentProject.fromJson).toList();
  }

  Future<AgentProject?> readProject(String id) async {
    final row = await _client
        .from('agent_projects')
        .select()
        .eq('id', id)
        .maybeSingle();
    return row == null ? null : AgentProject.fromJson(row);
  }

  Future<List<ProjectVersion>> readProjectVersions(String id) async {
    final rows = await _client
        .from('agent_project_versions')
        .select()
        .eq('project_id', id)
        .order('id', ascending: false);
    return rows.map(ProjectVersion.fromJson).toList();
  }

  Future<List<String>> readAllows() async {
    final rows = await _client
        .from('agent_allows')
        .select('rule')
        .order('created_at')
        .order('rule');
    return [for (final row in rows) '${row['rule']}'];
  }

  Future<List<AllowSet>> readAllowSets() async {
    final rows = await _client.from('agent_allow_sets').select().order('name');
    return rows.map(AllowSet.fromJson).toList();
  }

  Future<({List<AgentRole> roles, List<KeptSubscription> subscriptions})>
  readRoles() async {
    final roles = await _client.from('agent_roles').select().order('name');
    final subscriptions = await _client.from('agent_subscriptions').select();
    return (
      roles: roles.map(AgentRole.fromJson).toList(),
      subscriptions: subscriptions.map(KeptSubscription.fromJson).toList(),
    );
  }
}
