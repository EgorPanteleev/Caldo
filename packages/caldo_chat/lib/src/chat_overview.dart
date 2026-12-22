/// Common fields of a chat list or detail row. Each reader selects its
/// own additional columns, and older projections can omit optional fields.
extension type ChatOverview(Map<dynamic, dynamic> row) {
  String get id => row['id'] as String;
  String? get workerId => row['worker_id'] as String?;
  String get agent => row['agent'] as String;
  String get title => row['title'] as String? ?? '';
  String get prompt => row['prompt'] as String? ?? '';
  String get firstMessageExcerpt =>
      row['first_message_excerpt'] as String? ?? '';
  String? get model => row['model'] as String?;
  String? get dir => row['dir'] as String?;
  String? get state => row['state'] as String?;
  String? get mode => row['mode'] as String?;
  String? get projectId => row['project_id'] as String?;
  String? get parentId => row['parent_id'] as String?;
}
