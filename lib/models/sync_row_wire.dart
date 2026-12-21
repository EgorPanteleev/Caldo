/// The row envelope shared by the device and the MCP client. The pull
/// sequence is assigned by the server, so writes omit it.
class SyncRowWire {
  final String table;
  final String uuid;
  final Map<String, Object?>? data;
  final int updatedAt;
  final bool deleted;
  final int seq;

  final Object? _payload;

  const SyncRowWire({
    required this.table,
    required this.uuid,
    this.data,
    required this.updatedAt,
    this.deleted = false,
    this.seq = 0,
  }) : _payload = data;

  /// The device can retain an unrecognized payload for its quarantine.
  /// Other readers require the server to supply an object or null.
  SyncRowWire.fromJson(
    Map<String, Object?> json, {
    bool preserveMalformedPayload = false,
  }) : table = json['tbl'] as String,
       uuid = json['uuid'] as String,
       _payload = json['data'],
       data = _object(json['data'], preserveMalformedPayload),
       updatedAt = (json['updated_at'] as num).toInt(),
       deleted = json['deleted'] as bool? ?? false,
       seq = (json['seq'] as num?)?.toInt() ?? 0;

  static Map<String, Object?>? _object(Object? payload, bool preserve) {
    if (preserve && payload is! Map) return null;
    return (payload as Map?)?.cast<String, Object?>();
  }

  Map<String, Object?> toJson() => {
    'tbl': table,
    'uuid': uuid,
    if (!deleted) 'data': data ?? _payload,
    'updated_at': updatedAt,
    'deleted': deleted,
  };
}
