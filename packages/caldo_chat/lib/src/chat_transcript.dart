import 'dart:convert';
import 'dart:math';

import 'chat_item.dart';
import 'wire.dart';

/// Reconciles history, live items and local sends for one chat. Transport
/// controls which pages arrive and when their rows should be applied.
class ChatTranscript {
  static const _maxServerSeq = 0x7fffffff;
  static const _openingId = 'u${Wire.openingKey}';

  final DateTime Function() _now;
  final void Function(String key)? _acknowledge;
  final _byId = <String, ChatItem>{};
  final _queued = <String>{};
  List<ChatItem> _items = const [];
  Map<String, String> _pieces = const {};

  ChatTranscript({DateTime Function()? now, void Function(String)? acknowledge})
    : _now = now ?? DateTime.now,
      _acknowledge = acknowledge;

  List<ChatItem> get items => _items;
  Map<String, String> get pieces => _pieces;
  bool get hasOpening => _byId.containsKey(_openingId);

  bool confirmed(String id) => switch (_byId[id]) {
    final item? => !pending(item),
    null => false,
  };

  Iterable<ChatItem> get _confirmed =>
      items.reversed.where((item) => !pending(item));

  int get latestConfirmedSeq => _confirmed.firstOrNull?.seq ?? -1;

  DateTime? timeAt(int seq) =>
      _byId.values.where((item) => item.seq == seq).firstOrNull?.at;

  /// Pending local sends use sequence numbers above the server's 32-bit range.
  static bool pending(ChatItem item) => item.seq > _maxServerSeq;

  /// Returns true if any item changed. Even an identical confirmed echo can
  /// acknowledge its outgoing line, which may have finished sending meanwhile.
  bool take(Iterable<ChatItem> items, {bool history = false}) {
    var changed = false;
    var moved = false;
    var writing = _pieces;
    for (var item in items) {
      if (item.kind == 'user' && !pending(item) && item.id.startsWith('u')) {
        _acknowledge?.call(item.id.substring(1));
      }
      final was = _byId[item.id];
      // The persisted timestamp replaces the live estimate. A historical
      // item without a timestamp keeps its old value, including null.
      final at = item.at ?? (was != null ? was.at : (history ? null : _now()));
      final previous = was?.reaction;
      final incoming = item.reaction;
      final reaction =
          previous != null &&
              (incoming == null || incoming.version <= previous.version)
          ? previous
          : incoming;
      if (was != null &&
          was.seq == item.seq &&
          was.kind == item.kind &&
          _sameBody(was.body, item.body) &&
          was.at == at &&
          was.reaction == reaction) {
        continue;
      }
      if (at != item.at || reaction != item.reaction) {
        item = ChatItem(
          id: item.id,
          seq: item.seq,
          kind: item.kind,
          body: item.body,
          at: at,
          reaction: reaction,
        );
      }
      _byId[item.id] = item;
      changed = true;
      moved |= was == null || was.seq != item.seq;
      if (item.kind == 'text' && writing.containsKey(item.id)) {
        writing = {...writing}..remove(item.id);
      }
    }
    if (!changed) return false;
    _items = moved
        ? (_byId.values.toList()..sort((a, b) => a.seq.compareTo(b.seq)))
        : [for (final item in _items) _byId[item.id]!];
    _pieces = writing;
    return true;
  }

  bool said(
    String text,
    String key, {
    required List<Map<String, Object?>> files,
    DateTime? at,
  }) {
    if (text.trim().isEmpty && files.isEmpty) return false;
    final id = 'u$key';
    if (_byId.containsKey(id)) return false;
    return take([
      ChatItem(
        id: id,
        seq: max(_maxServerSeq + 1, items.lastOrNull?.seq ?? 0) + 1,
        kind: 'user',
        body: {'text': text, if (files.isNotEmpty) 'files': files},
        at: at?.toLocal(),
      ),
    ]);
  }

  bool opening(
    String text, {
    required List<Map<String, Object?>> files,
    DateTime? at,
  }) {
    final was = _byId[_openingId];
    if (was != null && !pending(was)) return false;
    if (text.trim().isEmpty && files.isEmpty) return unsaid(Wire.openingKey);
    final body = {'text': text, if (files.isNotEmpty) 'files': files};
    if (was != null && jsonEncode(was.body) == jsonEncode(body)) return false;
    return take([
      ChatItem(
        id: _openingId,
        seq: _maxServerSeq + 1,
        kind: 'user',
        body: body,
        at: at?.toLocal(),
      ),
    ]);
  }

  void queued(String key) => _queued.add(key);

  bool unsaid(String key) {
    final id = 'u$key';
    final item = _byId[id];
    if (item == null || !pending(item)) return false;
    _byId.remove(id);
    _items = [
      for (final item in items)
        if (item.id != id) item,
    ];
    return true;
  }

  bool edited(String id, String text) {
    final was = _byId[id];
    if (was == null) return false;
    return take([
      ChatItem(
        id: id,
        seq: was.seq,
        kind: was.kind,
        body: {...was.body, 'text': text, 'edited': true},
        at: was.at,
      ),
    ]);
  }

  bool reacted(String id, ChatReaction reaction) {
    final was = _byId[id];
    if (was == null) return false;
    return take([
      ChatItem(
        id: id,
        seq: was.seq,
        kind: was.kind,
        body: was.body,
        at: was.at,
        reaction: reaction,
      ),
    ]);
  }

  void piece(String id, int offset, String text) {
    if (_byId[id]?.kind == 'text') return;
    final current = _pieces[id] ?? '';
    // A replay can overlap the last piece. Leave any gap for the final item.
    if (offset > current.length || offset + text.length <= current.length) {
      return;
    }
    _pieces = {
      ..._pieces,
      id: current + text.substring(current.length - offset),
    };
  }

  /// Confirmed messages and sends already in the server inbox are safe to
  /// show again on reopen. A send still awaiting its insert may yet fail.
  List<ChatItem> recent(int count) => [
    ..._confirmed.take(count).toList().reversed,
    ...items.where(
      (item) =>
          pending(item) &&
          (_queued.contains(item.id.substring(1)) || item.id == _openingId),
    ),
  ];

  /// Seeds an empty transcript from a previously opened feed.
  void restoreRecent(List<ChatItem> saved) {
    assert(_items.isEmpty);
    _items = saved;
    _byId.addEntries(saved.map((item) => MapEntry(item.id, item)));
    _queued.addAll([
      for (final item in saved)
        if (pending(item)) item.id.substring(1),
    ]);
  }

  /// A disk snapshot can arrive after this opening's first live messages.
  void seedHistory(List<ChatItem> saved) {
    for (final item in saved) {
      _byId.putIfAbsent(item.id, () => item);
    }
    _items = _byId.values.toList()..sort((a, b) => a.seq.compareTo(b.seq));
  }

  void discardHistory(Set<String> ids) {
    for (final id in ids) {
      _byId.remove(id);
    }
    _items = [
      for (final item in _items)
        if (!ids.contains(item.id)) item,
    ];
  }
}

// Compare fields shallowly so repeated broadcasts can reuse the existing item.
bool _sameBody(Map<String, Object?> a, Map<String, Object?> b) =>
    identical(a, b) ||
    a.length == b.length &&
        a.entries.every(
          (entry) => b.containsKey(entry.key) && b[entry.key] == entry.value,
        );
