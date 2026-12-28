import 'dart:async';
import 'dart:io';

import 'package:caldo_worker/caldo_chat.dart'
    show ChatItem, ChatTranscript, ChatUsage, Wire;
import 'package:flutter/foundation.dart';
import 'package:supabase/supabase.dart';

import 'chat_cache.dart';
import 'package:caldo_worker/services/chat_files.dart';
import 'chat_line.dart' show chatBroadcastPayload;
import 'chat_photos.dart';
import 'chat_transfer.dart';
import 'local_chat.dart';

/// A chat's items, read from the newest page back and kept up by realtime; and the
/// words of an answer as they are written, heard on the chat's private
/// channel before the item that ends them is.
class TalkFeed extends ChangeNotifier {
  final SupabaseClient? _client;
  final String? _photoUser;
  final Future<void> Function() _photoReady;
  final String chat;

  static const _recentCount = 50;
  static const _latestPageSize = 16;
  static const _recentPageSize = 30;
  static const _olderPageSize = 200;
  final int _firstPageSize;
  static final _recent =
      Expando<({String user, Map<String, _Snapshot> chats})>();
  Map<String, _Snapshot>? _cache;
  final ChatHistoryCache? _disk;
  final String? _cacheOwner;
  final _cachedIds = <String>{};
  Set<String>? _openingLive = <String>{};
  // The worker can broadcast a new item before its first Postgres write.
  final _unconfirmedBroadcasts = <String>{};
  Future<void>? _cacheRead;
  Future<void> get cacheReady => _cacheRead ?? Future.value();

  ChatPlace? _place;
  ChatPlace? get place => _place;
  Future<void>? _findingPlace;
  Future<void>? get findingPlace => _findingPlace;

  void rememberPlace(ChatPlace? place) {
    final last = _place;
    if (_cacheRetired || (last == null && place == null)) return;
    if (place != null &&
        last != null &&
        place.id == last.id &&
        place.seq == last.seq &&
        place.offset == last.offset &&
        setEquals(place.open, last.open) &&
        setEquals(place.openRuns, last.openRuns) &&
        setEquals(place.shutRuns, last.shutRuns)) {
      return;
    }
    _place = place;
    if (_canCache) unawaited(_disk!.rememberPlace(_cacheOwner!, chat, place));
  }

  /// History came from a snapshot. Only fresh server pages establish
  /// coverage, even after live items have replaced cached versions.
  bool get openedFromCache => _openedFromCache;
  bool _openedFromCache = false;
  Timer? _cacheTimer;
  final _changedIds = <String>{};
  bool _readingCache = false;
  bool _cacheExhausted = false;
  bool _cacheRetired = false;
  final ChatTranscript _transcript;
  // Deletions and the worker's edit notices still occupy positions in
  // history and on disk. Show edits only on the original message.
  bool _hasHidden = false;
  final _deleted = <String>{};
  // A read of chat_in can arrive after the deletion response.
  final _retracted = <String>{};
  List<ChatItem>? _lastHistory;
  List<ChatItem> _visible = const [];

  bool _isVisible(ChatItem item) =>
      !_deleted.contains(item.id) &&
      !(item.kind == 'user' && item.body['edit'] != null);

  List<ChatItem> get items {
    final history = _transcript.items;
    if (!_hasHidden) return history;
    if (!identical(history, _lastHistory)) {
      _lastHistory = history;
      _visible = history.where(_isVisible).toList();
    }
    return _visible;
  }

  Iterable<ChatItem> _accepted(Iterable<ChatItem> incoming) sync* {
    for (final item in incoming) {
      if (item.kind == 'note' && item.body['deleted'] == true) {
        _deleted.add(item.id);
      } else if (_deleted.contains(item.id)) {
        continue;
      }
      if (!_hasHidden && !_isVisible(item)) _hasHidden = true;
      yield item;
    }
  }

  bool loaded = false;

  /// The first server page is still on its way. The reader can already
  /// see saved messages and scroll through earlier pages offline.
  bool get loadingLatest => _loadingLatest;
  bool _loadingLatest = false;

  /// Live replies and outgoing drafts can show while the view finds its
  /// opening position in the fetched history.
  List<ChatItem> get itemsWhileOpening => [
    for (final item in items)
      if (pending(item) || _openingLive?.contains(item.id) == true) item,
  ];

  void finishOpening() => _openingLive = null;

  /// Answers being written, by item: their words so far. Told apart from
  /// [items] so a word arriving redraws only the answer it is in.
  final pieces = ValueNotifier<Map<String, String>>(const {});

  /// The chat's state as last broadcast — sooner than its row, which the
  /// list of chats is read from; null once the row has caught up.
  final state = ValueNotifier<String?>(null);

  /// What the chat has spent as last broadcast: said on every request, its
  /// row only at a turn's end. Null until one is heard, then always at
  /// least as new as the row.
  final usage = ValueNotifier<ChatUsage?>(null);

  RealtimeChannel? _rows;
  VoidCallback? _detachLocal;

  /// Whether realtime is bringing [_rows]' changes as they happen.
  bool _heard = false;
  final VoidCallback? _release;

  final void Function(String key)? _deliveryFailed;
  Timer? _poll;
  bool _closed = false;

  /// The page of history being read, for whoever else wants it read.
  Future<void>? _historyRead;
  bool _readingRecent = false;
  bool _historyComplete = false;
  int? _before;
  Future<void>? _showHistoryAfter;
  Set<String>? _liveDuringHistory;

  int? _nextPageSize;
  bool _hasReadOlderPage = false;

  /// Whether everything the chat has said has been read.
  bool get historyComplete => _historyComplete;

  /// The page before the earliest item read, fetched as the reader scrolls
  /// up towards it. The whole history used to be read the moment a chat
  /// opened, five hundred items a page however long it ran — a long
  /// chat's every tool and its output, most of it never scrolled to.
  void wantOlder() {
    if (_historyComplete) return;
    if (_canCache &&
        !_readingCache &&
        !_cacheExhausted &&
        _transcript.items.isNotEmpty) {
      _cacheRead = _readCachedHistory(before: _transcript.items.first);
    }
    if (_nextPageSize != null || _before == null) return;
    // A short opening page can put the viewport near the top immediately.
    // Keep that automatic prefetch small even on a tall screen.
    _nextPageSize = !_hasReadOlderPage && _firstPageSize == _latestPageSize
        ? _recentPageSize
        : _olderPageSize;
    unawaited(_readHistory());
  }

  /// Use the same pages and cursors as scrolling, including offline reads.
  /// A failed read must leave the next attempt to the reader.
  Future<bool> loadOlderForReply() async {
    if (_closed || _historyComplete || _client == null) return false;
    final previous = _before;
    final first = _transcript.items.firstOrNull;
    wantOlder();
    await cacheReady;
    if (_transcript.items.firstOrNull != first) return true;
    await _readHistory();
    return !_closed && (_before != previous || _historyComplete);
  }

  /// [items] as they are, heard from nothing: for tests.
  @visibleForTesting
  TalkFeed.held(this.chat, List<ChatItem> items, {SupabaseClient? client})
    : _client = client,
      _photoUser = client?.auth.currentUser?.id,
      _photoReady = _readyForTest,
      _firstPageSize = _latestPageSize,
      _release = null,
      _deliveryFailed = null,
      _disk = null,
      _cacheOwner = null,
      _transcript = ChatTranscript() {
    _transcript.take(_accepted(items), history: true);
    _historyComplete = true;
    loaded = true;
  }

  static Future<void> _readyForTest() async {}

  /// Words of an answer as the channel brings them: for tests.
  @visibleForTesting
  void hear(Map<String, dynamic> message) => _piece(message);

  /// An item as the worker writes it: for tests.
  @visibleForTesting
  void hearItem(Map<String, dynamic> row) => _receiveItem(row);

  void _receiveItem(Map<String, dynamic> row, {bool stored = false}) {
    if (_closed) return;
    final id = row['id'] as String;
    if (_deleted.contains(id) && !_isDeletion(row)) return;
    _liveDuringHistory?.add(id);
    _cachedIds.remove(id);
    final becameLive = _openingLive?.add(id) ?? false;
    final firstStore = stored && _unconfirmedBroadcasts.remove(id);
    if (!stored && !_transcript.confirmed(id)) _unconfirmedBroadcasts.add(id);
    final changed = _take([row]);
    if (changed || firstStore) _queueCacheWrite([id]);
    if (becameLive && !changed) notifyListeners();
  }

  TalkFeed(
    SupabaseClient client,
    this.chat,
    RealtimeChannel line,
    VoidCallback release, {
    required Future<void> Function() photoReady,
    LocalChat? local,
    bool hasUnread = false,
    bool held = false,
    Future<void>? showHistoryAfter,
    void Function(String key)? writtenBack,
    void Function(String key)? deliveryFailed,
    ChatHistoryCache? disk,
  }) : _client = client,
       _photoUser = client.auth.currentUser?.id,
       _photoReady = photoReady,
       // Give the unread marker more room to fit in the first round trip.
       _firstPageSize = hasUnread ? _recentPageSize : _latestPageSize,
       _release = release,
       _showHistoryAfter = showHistoryAfter,
       _deliveryFailed = deliveryFailed,
       _disk = disk ?? ChatHistoryCache.instance,
       _cacheOwner = chatCacheOwner(client),
       _transcript = ChatTranscript(acknowledge: writtenBack) {
    _loadingLatest = true;
    final user = client.auth.currentUser?.id;
    if (user != null) {
      var recent = _recent[client];
      if (recent?.user != user) {
        recent = (user: user, chats: <String, _Snapshot>{});
        _recent[client] = recent;
      }
      final cache = _cache = recent!.chats;
      final saved = cache.remove(chat);
      if (saved != null) {
        cache[chat] = saved;
        _transcript.restoreRecent(_accepted(saved.items).toList());
        _unconfirmedBroadcasts.addAll(saved.unconfirmed);
        _cachedIds.addAll([
          for (final item in saved.items)
            if (!pending(item)) item.id,
        ]);
        _openedFromCache = saved.items.isNotEmpty;
        loaded = true;
      }
    }
    if (_canCache) {
      final latest = _cachedIds.isEmpty || items.isEmpty
          ? _readCachedHistory(
              before: _cachedIds.isEmpty ? null : _transcript.items.first,
            )
          : null;
      final place = _restorePlace(
        latest,
      ).whenComplete(() => _findingPlace = null);
      _findingPlace = place;
      _cacheRead = Future.wait<void>([?latest, place]);
    }
    _rows = client
        .channel('caldo-talk-$chat')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'chat_items',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'chat_id',
            value: chat,
          ),
          callback: (change) {
            if (change.eventType != PostgresChangeEvent.delete) {
              _receiveItem(change.newRecord, stored: true);
            }
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'chat_in',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'chat_id',
            value: chat,
          ),
          callback: (change) {
            final row = change.newRecord;
            if (row['delivery_issue'] == null) {
              if (row['kind'] == 'line' &&
                  row['key'] is String &&
                  (row['edit_version'] as int? ?? 0) > 0) {
                _queuedLine(row);
              }
              return;
            }
            if (row['key'] case final String key) {
              _deliveryFailed?.call(key);
              unsaid(key);
            }
          },
        )
        .subscribe(
          (status, _) => _heard = status == RealtimeSubscribeStatus.subscribed,
        );
    _detachLocal = local?.listen((output) {
      if (output['delta'] case final Map<String, dynamic> delta) _piece(delta);
    });
    line
        .onBroadcast(event: 'delta', callback: _piece)
        .onBroadcast(
          event: 'item',
          callback: (message) => _receiveItem(chatBroadcastPayload(message)),
        )
        .onBroadcast(
          event: 'state',
          callback: (message) {
            if (!_closed) {
              state.value = chatBroadcastPayload(message)['state'] as String?;
            }
          },
        )
        .onBroadcast(
          event: 'usage',
          callback: (message) {
            if (!_closed) {
              usage.value = ChatUsage.of(chatBroadcastPayload(message));
            }
          },
        );
    unawaited(_readHistory());
    // Include accepted lines replayed by the caller in this read.
    scheduleMicrotask(() => readQueued(held: held));
    // Realtime can drop a change; the last few are read again now and then.
    // Every six seconds that was half a megabyte a minute of tools' output
    // read again, with realtime there all along: then only every thirty.
    var ticks = 0;
    _poll = Timer.periodic(const Duration(seconds: 6), (_) {
      unawaited(_readHistory());
      if (_heard && ++ticks % 5 != 0) return;
      if (_before != null || _historyComplete) unawaited(_readRecent());
    });
  }

  bool get _canCache =>
      !_cacheRetired &&
      _disk?.enabled == true &&
      _cacheOwner != null &&
      _client?.auth.currentUser?.id == _photoUser;

  /// Whether older cached rows could still precede the opening marker.
  bool needsEarlierCache({int? seq, DateTime? since}) {
    final first = _transcript.items.firstOrNull;
    if (first == null) return false;
    if (seq != null) return first.seq > seq + 1;
    return first.seq > 1 && since != null && first.at?.isAfter(since) == true;
  }

  /// The latest snapshot can end many tool rows past the first unread
  /// reply. Look behind it locally while the server reads its own pages.
  Future<void> readCachedBack({int? seq, DateTime? since}) async {
    await cacheReady;
    for (var page = 0; page < 5; page++) {
      if (_closed ||
          !_canCache ||
          _cacheExhausted ||
          _readingCache ||
          !openedFromCache ||
          !needsEarlierCache(seq: seq, since: since) ||
          reaches(seq: seq, since: since)) {
        return;
      }
      // A full page of hidden items advances history without adding a bubble.
      final first = _transcript.items.first;
      await (_cacheRead = _readCachedHistory(before: first));
      final earliest = _transcript.items.firstOrNull;
      if (earliest == null || earliest.id == first.id) return;
    }
  }

  /// A return to distant history should cost one local page, even offline.
  /// Leave the latest page and its server cursor in charge of reconciliation.
  Future<void> _restorePlace(Future<void>? latest) async {
    final saved = await _disk!.readPlace(_cacheOwner!, chat);
    if (saved == null || _closed || !_canCache) return;
    await latest;
    if (_closed || !_canCache) return;
    // Include neighbours above the anchor for day and group boundaries.
    if (!_historyComplete &&
        (items.isEmpty ||
            items.first.seq >= saved.seq - 1 ||
            !items.any((item) => item.id == saved.id))) {
      await _readCachedHistory(from: saved.seq - _recentCount ~/ 3);
    }
    if (!_closed && _canCache) _place = saved;
  }

  /// Keep a distant search result and its neighbours as a separate range,
  /// just like a saved viewport. Only backwards paging proves continuity
  /// from the newest message for read markers and gap controls.
  Future<ChatItem?> searchResult(ChatItem target) async {
    await _historyRead;
    await cacheReady;
    if (!_current) return null;
    if (_client != null && !reaches(seq: target.seq - 1)) {
      await _searchPage(from: target.seq - _recentCount ~/ 3);
    }
    if (!_current) return null;
    return items.where((item) => item.id == target.id).firstOrNull;
  }

  bool get _current =>
      !_closed && !_cacheRetired && _client?.auth.currentUser?.id == _photoUser;
  bool _searchRange = false;
  bool _readingRange = false;
  bool _rangeAtStart = false;

  /// Scrolling up from a match near the beginning must not automatically
  /// fetch every intervening page from the foot of a long conversation.
  void wantAboveViewport() {
    final first = _transcript.items.firstOrNull;
    if (!_searchRange || first == null || reaches(seq: first.seq - 1)) {
      wantOlder();
    } else if (!_readingRange && !_rangeAtStart && _current) {
      unawaited(_searchPage(before: first));
    }
  }

  Future<void> _searchPage({int? from, ChatItem? before}) async {
    _readingRange = true;
    try {
      final query = _rowsForChat();
      final rows =
          await (before == null
                  ? query.gte('seq', from!)
                  : query.lt('seq', before.seq))
              .order('seq', ascending: before == null)
              .limit(_recentCount);
      if (!_current) return;
      _searchRange = true;
      _rangeAtStart = before != null && rows.length < _recentCount;
      final live = {
        for (final item in _transcript.items)
          if (!_cachedIds.contains(item.id)) item.id,
      };
      final page = rows
          .where(
            (row) =>
                !live.contains(row['id']) &&
                !reaches(seq: (row['seq'] as int) - 1),
          )
          .toList();
      final ids = page.map((row) => row['id'] as String).toSet();
      _cachedIds.addAll(ids);
      loaded = true;
      _take(page, history: true);
      _queueCacheWrite(ids);
    } catch (_) {
      if (_canCache && _current) {
        await _readCachedHistory(from: from, before: before);
      }
    } finally {
      _readingRange = false;
    }
  }

  /// A saved viewport and the newest page need not touch. The intervening
  /// messages may already be available on this device while offline.
  Future<void> fillGap(int after) async {
    if (_canCache && !_readingCache && !reaches(seq: after)) {
      await (_cacheRead = _readCachedHistory(from: after + 1));
    }
    if (!_closed) await readBack(seq: after);
  }

  Future<void> _readCachedHistory({ChatItem? before, int? from}) async {
    _readingCache = true;
    final serverCursor = _before;
    final entrance = _showHistoryAfter;
    final saved = await _disk!.readItems(
      _cacheOwner!,
      chat,
      before: before,
      from: from,
      limit: _recentCount,
    );
    // The disk page can beat the network by a full slide. Hold its
    // layout too, rechecking live rows and server coverage on arrival.
    if (entrance != null) await entrance;
    _readingCache = false;
    if (_closed ||
        !_canCache ||
        (from == null && _before != serverCursor) ||
        _historyComplete) {
      return;
    }
    if (from == null) _cacheExhausted = saved.length < _recentCount;
    final known = _transcript.items.map((item) => item.id).toSet();
    final missing = <ChatItem>[];
    final deletions = <ChatItem>[];
    for (final item in _accepted(saved)) {
      if (_deleted.contains(item.id)) {
        // A replay can beat the disk read. Replace its body in the
        // transcript itself so the next in-memory snapshot stays deleted.
        _unconfirmedBroadcasts.remove(item.id);
        deletions.add(item);
      } else if (!known.contains(item.id) &&
          (_before == null || item.seq < _before!)) {
        missing.add(item);
      } else {
        continue;
      }
      _cachedIds.add(item.id);
    }
    if (missing.isEmpty && deletions.isEmpty) return;
    if (missing.isNotEmpty) _transcript.seedHistory(missing);
    if (deletions.isNotEmpty) {
      _transcript.take(deletions, history: true);
      _showPieces();
    }
    if (_before == null) _openedFromCache = true;
    loaded = true;
    if (from == null && items.isEmpty && !_cacheExhausted) {
      return _readCachedHistory(before: saved.first);
    }
    notifyListeners();
  }

  void _queueCacheWrite(Iterable<String> ids) {
    if (!_canCache || _closed) return;
    _changedIds.addAll(ids);
    _cacheTimer ??= Timer(const Duration(seconds: 1), _writeCache);
  }

  void _writeCache() {
    _cacheTimer?.cancel();
    _cacheTimer = null;
    if (!_canCache) return;
    unawaited(
      _disk!.rememberItems(_cacheOwner!, chat, [
        for (final item in _transcript.items)
          if (_changedIds.contains(item.id) &&
              !_unconfirmedBroadcasts.contains(item.id))
            item,
      ]),
    );
    _changedIds.clear();
  }

  /// Deletion can arrive while a route is still open or its write is queued.
  void retireCache() {
    _cacheRetired = true;
    _cacheTimer?.cancel();
  }

  static void forgetCached(SupabaseClient client, String chat) {
    _recent[client]?.chats.remove(chat);
    final owner = chatCacheOwner(client);
    if (owner != null) unawaited(ChatHistoryCache.instance.forget(owner, chat));
  }

  // Select every column so older servers without the timestamp also answer.
  PostgrestFilterBuilder<List<Map<String, dynamic>>> _rowsForChat() =>
      _client!.from('chat_items').select().eq('chat_id', chat);

  Future<void> _readHistory() {
    if (_historyComplete) return Future.value();
    return _historyRead ??= _readHistoryNow().whenComplete(
      () => _historyRead = null,
    );
  }

  /// Whether this session's pages reach back to the item [seq], or to what
  /// was said by [since]: everything said after is among [items]. Items
  /// kept from the chat's last opening may leave a gap before the newest
  /// page, so only what was read now counts.
  bool reaches({int? seq, DateTime? since}) {
    if (_historyComplete) return true;
    final before = _before;
    if (before == null) return false;
    if (seq != null) return before <= seq + 1;
    if (since == null) return true;
    final at = _transcript.timeAt(before);
    return at == null || !at.isAfter(since);
  }

  /// Hidden positions also count towards a continuous cached unread page.
  bool continuousToReply(int through) {
    // TranscriptLayout.newAt skips outgoing rows and may fold the first
    // agent item into an earlier run. Check the whole path to that item.
    var previous = through;
    for (final item in _transcript.items) {
      if (item.seq <= through) continue;
      if (pending(item)) break;
      if (item.seq > previous + 1 && !reaches(seq: previous)) {
        return false;
      }
      if (item.kind != 'user' && _isVisible(item)) break;
      previous = item.seq;
    }
    return true;
  }

  /// Indices where saved ranges meet without a server page joining them.
  /// A confirmed page can itself skip positions. Once it reaches the
  /// earlier row, there is nothing left to fetch between the two.
  Set<int> get gapsBefore {
    if (_historyComplete || !loaded) return const {};
    // Hidden positions cover their sequence even though the next visible
    // item has a different index in the transcript.
    final gaps = <int>{};
    int? previous;
    var visible = 0;
    for (final item in _transcript.items) {
      if (pending(item)) break;
      if (previous != null &&
          visible > 0 &&
          item.seq > previous + 1 &&
          !reaches(seq: previous)) {
        gaps.add(visible);
      }
      previous = item.seq;
      if (_isVisible(item)) visible++;
    }
    gaps.remove(visible);
    return gaps;
  }

  /// Pages read back, up to [pages] of them, until they [reaches] [seq] or
  /// [since]: so a chat opens at the first thing unread.
  Future<void> readBack({int? seq, DateTime? since, int pages = 5}) async {
    if (_client == null) return;
    if (_before == null) {
      await _readHistory();
      // No cursor after a failed opening. Leave retries to the poll.
      if (_before == null) return;
    }
    while (!_closed && pages-- > 0 && !reaches(seq: seq, since: since)) {
      _nextPageSize = _olderPageSize;
      await _readHistory();
    }
  }

  Future<void> _readHistoryNow() async {
    try {
      while (!_closed && !_historyComplete) {
        final before = _before;
        // The latest page at once; one before it only when wanted.
        final limit = before == null ? _firstPageSize : _nextPageSize;
        if (limit == null) break;
        final query = _rowsForChat();
        final entrance = _showHistoryAfter;
        final live = _liveDuringHistory = <String>{};
        // seq is required. Match a backward scan of chat_items_in_order
        // so Postgres can stop at the limit without sorting the transcript.
        final rows = await (before == null ? query : query.lt('seq', before))
            .order('seq', ascending: false, nullsFirst: true)
            .limit(limit);
        // Fetch during the slide, but merge and lay out the fetched history
        // once it ends. Live messages can still show immediately.
        if (entrance != null) {
          await entrance;
          _showHistoryAfter = null;
        }
        if (_closed) return;
        if (rows.isNotEmpty) _before = rows.last['seq'] as int;
        _historyComplete = rows.length < limit;
        loaded = true;
        if (before != null) {
          _nextPageSize = null;
          _hasReadOlderPage = true;
        }
        final fetched = rows.map((row) => row['id'] as String).toSet();
        _unconfirmedBroadcasts.removeAll(fetched);
        _retireSnapshot(fetched, live, before);
        // The saved page can contain an older version of an item heard
        // since this request started. Its row still counts for pagination.
        var apply = rows;
        if (live.isNotEmpty) {
          apply = [];
          for (final row in rows) {
            final id = row['id'] as String;
            if (!live.contains(id) || _isDeletion(row)) {
              apply.add(row);
            } else if (ChatItem.reactionFromJson(row) case final reaction?) {
              // A newer worker broadcast may carry no reaction of its own.
              _transcript.reacted(id, reaction);
            }
          }
        }
        _take(apply, history: true, announce: false);
        if (before == null) _loadingLatest = false;
        if (_canCache) {
          // A live item can have been stored after the request started.
          unawaited(
            _disk!.rememberItems(
              _cacheOwner!,
              chat,
              [
                for (final item in _transcript.items)
                  if (fetched.contains(item.id) ||
                      (live.contains(item.id) &&
                          !_unconfirmedBroadcasts.contains(item.id)))
                    item,
              ],
              page: (from: _historyComplete ? null : _before, before: before),
            ),
          );
        }
        // A page of hidden items leaves no scroll view to request the next one.
        if (items.isEmpty && !_historyComplete) _nextPageSize = _olderPageSize;
        // A page can reach the unread marker without changing a visible row.
        notifyListeners();
      }
    } catch (_) {
      // Resume at the same page on the next poll, or the next scroll.
      _nextPageSize = null;
      if (_loadingLatest && !_closed) {
        _loadingLatest = false;
        notifyListeners();
      }
    } finally {
      _liveDuringHistory = null;
    }
  }

  void _retireSnapshot(Set<String> fetched, Set<String> live, int? before) {
    // Keep saved rows outside the refreshed window available offline.
    // gapsBefore separates them until the intervening pages arrive.
    _cachedIds.removeAll(fetched);
    _cachedIds.removeAll(live);
    _cachedIds.removeAll(_unconfirmedBroadcasts);
    final discard = <String>{};
    for (final item in _transcript.items) {
      final older = _before != null && item.seq < _before!;
      if (_cachedIds.contains(item.id)) {
        if (_historyComplete || !older) discard.add(item.id);
      } else if (before == null && older) {
        // A broadcast outside the refreshed window will return via paging.
        discard.add(item.id);
      }
    }
    if (discard.isEmpty) return;
    _transcript.discardHistory(discard);
    _unconfirmedBroadcasts.removeAll(discard);
    _cachedIds.removeAll(discard);
  }

  Future<void> _readRecent() async {
    if (_readingRecent) return;
    _readingRecent = true;
    try {
      var from = latestConfirmedSeq - 40;
      while (!_closed) {
        final rows = await _rowsForChat()
            .gte('seq', from)
            .order('seq', ascending: true)
            .limit(500);
        final unconfirmedCount = _unconfirmedBroadcasts.length;
        _unconfirmedBroadcasts.removeAll(
          rows.map((row) => row['id'] as String),
        );
        if (_take(rows, history: true) ||
            _unconfirmedBroadcasts.length != unconfirmedCount) {
          _queueCacheWrite(rows.map((row) => row['id'] as String));
        }
        if (rows.length < 500) break;
        from = (rows.last['seq'] as int) + 1;
      }
    } catch (_) {
      // Realtime can still deliver updates until the next poll.
    } finally {
      _readingRecent = false;
    }
  }

  int get latestConfirmedSeq => _transcript.latestConfirmedSeq;

  bool _take(
    List<Map<String, dynamic>> rows, {
    bool history = false,
    bool announce = true,
  }) {
    if (_closed) return false;
    // A fetched confirmation replaces its optimistic row by ID.
    _openingLive?.addAll(items.where(pending).map((item) => item.id));
    if (_transcript.take(
      _accepted(rows.map(ChatItem.fromJson)),
      history: history,
    )) {
      _changed(announce: announce);
      return true;
    }
    return false;
  }

  void _changed({bool announce = true}) {
    _showPieces();
    if (announce) {
      if (_hasHidden && items.isEmpty) wantOlder();
      notifyListeners();
    }
  }

  /// The user's words shown at once, before the worker has said them back;
  /// its item, when it comes by the same id, takes their place.
  void said(
    String text,
    String key, {
    List<Map<String, Object?>> files = const [],
    DateTime? at,
    int editVersion = 0,
  }) {
    if (_closed || _retracted.contains(key)) return;
    var changed = _transcript.said(text, key, files: files, at: at);
    if (editVersion > 0) {
      final was = items.where((item) => item.id == 'u$key').firstOrNull;
      if (was != null &&
          pending(was) &&
          editVersion > (was.body['edit_version'] as int? ?? 0)) {
        changed = _transcript.take([
          ChatItem(
            id: was.id,
            seq: was.seq,
            kind: was.kind,
            at: was.at,
            body: {...was.body, 'text': text, 'edit_version': editVersion},
          ),
        ]);
      }
    }
    if (changed) _changed();
  }

  /// The first message of a held chat, ahead of any later local sends.
  void opening(
    String text, {
    List<Map<String, Object?>> files = const [],
    DateTime? at,
  }) {
    if (!_closed && _transcript.opening(text, files: files, at: at)) {
      _changed();
    }
  }

  /// A chat begun and not yet heard from: its first message, [text] with
  /// [files], shown on its way as [opening] shows it while held. Its
  /// worker says it back only once it has made the chat's folder and
  /// started its program — seconds after taking it — and the chat showed
  /// nothing meanwhile if opened, or opened again, once taken. Not for a
  /// chat that has said anything of the user's already: one begun anew
  /// without its opening, or from before openings were said back so.
  Future<void> openingOnItsWay(
    String text, {
    List<Map<String, Object?>> files = const [],
    DateTime? at,
  }) async {
    if (_transcript.hasOpening) return;
    if (_client != null) {
      await _readHistory();
      if (!_historyComplete) return;
    }
    if (_closed || items.any((i) => i.kind == 'user' && !pending(i))) return;
    opening(text, files: files, at: at);
  }

  int _queueRead = 0;

  /// Lines sent and still waiting in `chat_in` for a worker that is away:
  /// shown as on their way, as they were when sent, after the app has been
  /// closed in between. Each keeps its key, so the worker's item replaces
  /// it.
  Future<void> readQueued({required bool held}) async {
    if (_closed) return;
    final read = ++_queueRead;
    // A held chat cannot consume lines. Only reconcile previously accepted
    // sends, never an upload or the opening (which lives on chats).
    final missing = <String>{
      if (held)
        for (final item in _transcript.recent(0))
          if (item.id != 'u${Wire.openingKey}') item.id.substring(1),
    };
    try {
      final rows = await _client!
          .from('chat_in')
          .select()
          .eq('chat_id', chat)
          .eq('kind', 'line')
          .not('key', 'is', null)
          .order('id', ascending: true);
      if (_closed ||
          read != _queueRead ||
          _client.auth.currentUser?.id != _photoUser) {
        return;
      }
      for (final row in rows) {
        missing.remove(row['key']);
        if (row['delivery_issue'] != null) {
          final key = row['key'] as String;
          _deliveryFailed?.call(key);
          unsaid(key);
          continue;
        }
        _queuedLine(row);
      }
      // A full PostgREST page can omit later messages.
      if (rows.length < 1000) {
        for (final key in missing) {
          _deliveryFailed?.call(key);
          _retracted.add(key);
          unsaid(key);
        }
      }
    } catch (_) {
      // Shown when the worker writes them back.
    }
  }

  void _queuedLine(Map row) {
    final files = row['files'];
    said(
      row['data'] as String? ?? '',
      row['key'] as String,
      editVersion: row['edit_version'] as int? ?? 0,
      files: files is List
          ? [for (final f in files.whereType<Map>()) f.cast()]
          : const [],
      at: DateTime.tryParse(row['created_at'] as String? ?? ''),
    );
    queued(row['key'] as String);
  }

  /// Words shown by [said] kept in `chat_in`: they wait there for the worker.
  void queued(String key) => _transcript.queued(key);

  /// Takes back an outgoing line if the worker has yet to confirm it.
  void unsaid(String key) {
    if (!_closed && _transcript.unsaid(key)) _changed();
  }

  /// Whether the worker has echoed an outgoing line with this key.
  bool acknowledged(String key) => _transcript.confirmed('u$key');

  /// Whether [item] is still on its way to the agent.
  static bool pending(ChatItem item) => ChatTranscript.pending(item);

  static bool _isDeletion(Map<String, dynamic> row) =>
      row['kind'] == 'note' && row['body']?['deleted'] == true;

  Future<void> deleteMessages(List<ChatItem> messages) async {
    final client = _client;
    if (_closed ||
        client == null ||
        client.auth.currentUser?.id != _photoUser ||
        messages.isEmpty ||
        messages.any(pending)) {
      throw StateError('Messages unavailable');
    }
    final ids = messages.map((item) => item.id).toSet();
    await client.rpc<void>(
      'delete_chat_messages',
      params: {'p_chat': chat, 'p_ids': ids.toList()},
    );
    await applyDeletion(messages);
  }

  /// Apply only after the server committed the entire selection. Inbox
  /// messages have no transcript position to preserve.
  Future<void> applyDeletion(List<ChatItem> messages) async {
    _cache?.remove(chat);
    final confirmed = <ChatItem>[];
    var changed = false;
    for (final item in messages) {
      if (!pending(item)) {
        confirmed.add(item);
        continue;
      }
      final key = item.id.substring(1);
      if (key != Wire.openingKey) _retracted.add(key);
      if (!_closed) changed |= _transcript.unsaid(key);
    }
    final deleted = [
      for (final item in confirmed)
        ChatItem(
          id: item.id,
          seq: item.seq,
          kind: 'note',
          body: const {'deleted': true},
          at: item.at,
        ),
    ];
    // The route may have closed while the server was confirming deletion.
    if (!_closed) {
      final ids = confirmed.map((item) => item.id);
      _liveDuringHistory?.addAll(ids);
      _unconfirmedBroadcasts.removeAll(ids);
      if (_transcript.take(_accepted(deleted)) || changed) _changed();
    }
    if (_canCache && deleted.isNotEmpty) {
      await _disk!.rememberItems(_cacheOwner!, chat, deleted);
    }
  }

  bool canReact(ChatItem item) =>
      _client != null &&
      item.reaction != null &&
      !pending(item) &&
      (item.kind == 'user' || item.kind == 'text');

  final _savingReactions = <String>{};

  Future<void> setReaction(ChatItem item, String? emoji) async {
    if (_closed || !canReact(item) || !_savingReactions.add(item.id)) return;
    try {
      // Only write the reaction. The worker may edit the message meanwhile.
      final row = await _client!
          .from('chat_items')
          .update({'reaction': emoji})
          .eq('chat_id', chat)
          .eq('id', item.id)
          .select('reaction,reaction_version')
          .single();
      final reaction = ChatItem.reactionFromJson(row)!;
      if (!_closed && _transcript.reacted(item.id, reaction)) {
        _changed();
        _queueCacheWrite([item.id]);
      }
    } finally {
      _savingReactions.remove(item.id);
    }
  }

  /// A message of the user's shown edited at once, before the worker has
  /// written it so.
  void edited(String id, String text) {
    if (!_closed && _transcript.edited(id, text)) _changed();
  }

  /// The photos, files and links already available in the transcript.
  List<ChatItem> get loadedShared => [
    for (final item in items.reversed)
      if ((item.kind == 'user' || item.kind == 'text') &&
          (item.body['files'] is List || item.text.contains('http')))
        item,
  ];

  /// What was shared in the chat, newest first: its words that carry
  /// files or links, from the user and its agent — read afresh from the
  /// server, as [items] holds only the pages scrolled to. Its profile's
  /// Files and Links.
  Future<List<ChatItem>> shared() async {
    final client = _client;
    if (client == null) return loadedShared;
    final rows = await _rowsForChat()
        .inFilter('kind', ['user', 'text'])
        .or('body->files.not.is.null,body->>text.ilike.*http*')
        .order('seq', ascending: false)
        .limit(300);
    return rows.map(ChatItem.fromJson).where(_isVisible).toList();
  }

  ChatPhoto? knownPhoto(String key) {
    final client = _client;
    final user = _photoUser;
    if (client == null || user == null || !_canReadPhoto(client, user, key)) {
      return null;
    }
    return ChatPhotos.instance.known(client, user, key);
  }

  bool _canReadPhoto(SupabaseClient client, String user, String key) =>
      user == client.auth.currentUser?.id &&
      ChatFiles.objectId(chat, key) != null;

  ChatTransfer? downloadOf(String key) {
    final client = _client;
    final user = _photoUser;
    if (client == null || user == null || !_canReadPhoto(client, user, key)) {
      return null;
    }
    return ChatPhotos.instance.downloadOf(client, user, key);
  }

  Future<File> video(String key, int? bytes) async {
    final client = _client;
    final user = _photoUser;
    if (client == null || user == null || !_canReadPhoto(client, user, key)) {
      throw StateError('Video unavailable');
    }
    return ChatPhotos.instance.video(client, user, key, bytes, _photoReady);
  }

  Future<ChatPhoto> photo(
    String key, {
    bool refresh = false,
    int? bytes,
  }) async {
    final client = _client;
    final user = _photoUser;
    if (client == null || user == null || !_canReadPhoto(client, user, key)) {
      throw StateError('Photo unavailable');
    }
    return ChatPhotos.instance.read(
      client,
      user,
      key,
      // Only a cloud read needs to wait for the first upload.
      _photoReady,
      bytes: bytes,
      refresh: refresh,
    );
  }

  void _piece(Map<String, dynamic> message) {
    if (_closed) return;
    final p = chatBroadcastPayload(message);
    final id = p['id'], at = p['at'], text = p['text'];
    if (id is! String || at is! int || text is! String) return;
    if (_deleted.contains(id)) return;
    // TLS and Realtime carry the same offsets. Only repaint a new suffix.
    final previous = _transcript.pieces;
    _transcript.piece(id, at, text);
    if (identical(previous, _transcript.pieces)) return;
    if (_transcript.pieces.containsKey(id)) _openingLive?.add(id);
    _showPieces();
  }

  void _showPieces() {
    final writing = _transcript.pieces;
    pieces.value = writing.keys.any(_deleted.contains)
        ? (Map.of(writing)..removeWhere((id, _) => _deleted.contains(id)))
        : writing;
  }

  @override
  void dispose() {
    _closed = true;
    _poll?.cancel();
    if (_cacheTimer != null) _writeCache();
    final cache = _cache;
    if (loaded &&
        cache != null &&
        !_cacheRetired &&
        _client?.auth.currentUser?.id == _photoUser) {
      cache.remove(chat);
      final saved = _transcript.recent(_recentCount);
      cache[chat] = (
        items: saved,
        unconfirmed: {
          for (final item in saved)
            if (_unconfirmedBroadcasts.contains(item.id)) item.id,
        },
      );
      if (cache.length > 12) cache.remove(cache.keys.first);
    }
    final rows = _rows;
    if (rows != null) unawaited(_client?.removeChannel(rows));
    _detachLocal?.call();
    _release?.call();
    pieces.dispose();
    state.dispose();
    usage.dispose();
    super.dispose();
  }
}

typedef _Snapshot = ({List<ChatItem> items, Set<String> unconfirmed});
