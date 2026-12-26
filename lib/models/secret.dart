import 'dart:convert';

/// Templates only suggest fields. Filled lines travel with the secret even
/// when its type changes.
enum SecretKind {
  login,
  card([SecretSlot.cardNumber, SecretSlot.expiry, SecretSlot.securityCode]),
  wifi([SecretSlot.network]),
  pin([SecretSlot.pin]),
  note;

  final List<SecretSlot> slots;

  const SecretKind([this.slots = const []]);
}

enum SecretSlot {
  cardNumber,
  expiry,
  securityCode,
  network,
  pin;

  bool get hidden => this != network && this != expiry;
}

/// A line of a secret beyond the usual ones — a PIN, a card's number, a
/// recovery code — with whether it is kept out of sight like a password.
class SecretField {
  final String name;
  final String value;
  final bool _hidden;
  bool get hidden => _hidden || (slot?.hidden ?? false);

  /// A stable label for a template field. Keep the written name too so
  /// versions without templates can still show it as a custom field.
  final SecretSlot? slot;

  const SecretField({
    this.name = '',
    this.value = '',
    bool hidden = false,
    this.slot,
  }) : _hidden = hidden;

  SecretField copyWith({String? name, String? value, bool? hidden}) =>
      SecretField(
        slot: slot,
        name: name ?? this.name,
        value: value ?? this.value,
        hidden: hidden ?? this.hidden,
      );

  Map<String, Object?> toJson() => {
    if (slot != null) 'slot': slot!.name,
    'name': name,
    'value': value,
    if (hidden) 'hidden': true,
  };

  factory SecretField.fromJson(Map<String, Object?> json) => SecretField(
    slot: SecretSlot.values.asNameMap()[json['slot']],
    name: json['name'] as String? ?? '',
    value: json['value'] as String? ?? '',
    hidden: json['hidden'] as bool? ?? false,
  );
}

/// One thing kept in the vault, as it is once opened.
///
/// Everything a user typed — its name included — is sealed together into
/// one box; the database and the server see only the box, its uuid and
/// when it was made.
class Secret {
  /// The row's uuid, made before it is first sealed (the box is bound to
  /// it); null for one not yet saved.
  final String? uuid;
  final SecretKind kind;
  final String title;
  final String login;
  final String password;
  final String website;
  final String notes;
  final List<SecretField> fields;
  final int createdAt;

  /// When the row was last written, from the database's own stamp.
  final int updatedAt;

  const Secret({
    this.uuid,
    this.kind = SecretKind.login,
    this.title = '',
    this.login = '',
    this.password = '',
    this.website = '',
    this.notes = '',
    this.fields = const [],
    this.createdAt = 0,
    this.updatedAt = 0,
  });

  Secret copyWith({
    String? uuid,
    SecretKind? kind,
    String? title,
    String? login,
    String? password,
    String? website,
    String? notes,
    List<SecretField>? fields,
    int? createdAt,
    int? updatedAt,
  }) => Secret(
    uuid: uuid ?? this.uuid,
    kind: kind ?? this.kind,
    title: title ?? this.title,
    login: login ?? this.login,
    password: password ?? this.password,
    website: website ?? this.website,
    notes: notes ?? this.notes,
    fields: fields ?? this.fields,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  /// What goes into the box. Empty lines are left out, so a box says no
  /// more than it has to about what kind of secret it is.
  String seal() => jsonEncode({
    if (kind != SecretKind.login) 'kind': kind.name,
    'title': title,
    if (login.isNotEmpty) 'login': login,
    if (password.isNotEmpty) 'password': password,
    if (website.isNotEmpty) 'website': website,
    if (notes.isNotEmpty) 'notes': notes,
    if (fields.isNotEmpty) 'fields': [for (final f in fields) f.toJson()],
  });

  factory Secret.opened(
    String text, {
    required String uuid,
    required int createdAt,
    required int updatedAt,
  }) {
    final json = jsonDecode(text) as Map<String, Object?>;
    return Secret(
      uuid: uuid,
      kind: SecretKind.values.asNameMap()[json['kind']] ?? SecretKind.login,
      title: json['title'] as String? ?? '',
      login: json['login'] as String? ?? '',
      password: json['password'] as String? ?? '',
      website: json['website'] as String? ?? '',
      notes: json['notes'] as String? ?? '',
      fields: [
        for (final f in json['fields'] as List? ?? const [])
          SecretField.fromJson((f as Map).cast<String, Object?>()),
      ],
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  /// Keep the original text for copying, even if it isn't a web address.
  /// Only infer HTTPS for a bare domain, never for another URL scheme.
  Uri? get websiteUri {
    final text = website.trim();
    if (text.isEmpty || RegExp(r'[\s\\\x00-\x1f]').hasMatch(text)) return null;
    final bare = !RegExp(r'^https?://', caseSensitive: false).hasMatch(text);
    final uri = Uri.tryParse(bare ? 'https://$text' : text);
    if (uri == null ||
        uri.host.isEmpty ||
        uri.host.startsWith('.') ||
        uri.host.contains('..') ||
        uri.userInfo.isNotEmpty ||
        uri.port < 1 ||
        uri.port > 65535 ||
        (bare && !uri.host.contains('.'))) {
      return null;
    }
    return uri;
  }

  /// Whether [query] is in what the list shows of it, or in its website —
  /// never in the password or anything hidden.
  bool matches(String query) {
    final needle = query.toLowerCase();
    return title.toLowerCase().contains(needle) ||
        login.toLowerCase().contains(needle) ||
        website.toLowerCase().contains(needle);
  }
}
