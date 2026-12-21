import 'package:supabase/supabase.dart';

/// The Storage side of explicit account removal. Its owner is captured
/// before deleting any files.
class AccountAttachmentDeletion {
  final SupabaseClient _client;
  final String _owner;

  AccountAttachmentDeletion(this._client, this._owner);

  StorageFileApi get _bucket => _client.storage.from('attachments');

  static const _page = 1000;

  Future<Set<String>> _deletionKeys() async {
    final kept = <String>{};
    for (var offset = 0; ; offset += _page) {
      final page = await _bucket.list(
        path: _owner,
        searchOptions: SearchOptions(limit: _page, offset: offset),
      );
      for (final f in page) {
        // A folder has no id; there are none in a home of files alone.
        if (f.id == null) continue;
        kept.add(f.name);
      }
      if (page.length < _page) return kept;
    }
  }

  Future<String?> setAccountDeletion(bool active) async {
    try {
      final token = await _client.rpc(
        'set_attachment_account_deletion',
        params: {'p_active': active},
      );
      return token as String?;
    } on PostgrestException catch (error) {
      // Older servers still authorize the explicit Storage call directly.
      if (error.code == 'PGRST202') return null;
      rethrow;
    }
  }

  Future<void> removeAll({String? deletionToken}) async {
    final keys = (await _deletionKeys()).toList();
    final bucket = _bucket;
    if (deletionToken != null) {
      bucket.setHeader('x-caldo-account-deletion', deletionToken);
    }
    for (var i = 0; i < keys.length; i += _page) {
      final some = keys.sublist(i, (i + _page).clamp(0, keys.length));
      await bucket.remove([for (final k in some) '$_owner/$k']);
    }
  }
}
