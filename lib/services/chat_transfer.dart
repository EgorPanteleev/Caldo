import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:caldo_worker/services/chat_files.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase/supabase.dart';

class ChatTransferCancelled implements Exception {
  const ChatTransferCancelled();
}

typedef ChatBytes = ({int bytes, int? total});

/// File boundaries change the active bubble. Byte updates only change its overlay.
class ChatUpload extends ValueNotifier<int?> {
  ChatUpload() : super(null);

  ChatTransfer? transfer;
}

/// One Storage object, including any retries. The HTTP stream counts payload
/// bytes only, excluding the multipart envelope and the inbox receipt.
class ChatTransfer extends ValueNotifier<ChatBytes?> {
  ChatTransfer() : super(null);

  final _abort = Completer<void>();
  File? source;

  void cancel() {
    if (value != null && !_abort.isCompleted) _abort.complete();
  }

  void check() {
    if (_abort.isCompleted) throw const ChatTransferCancelled();
  }

  void finish() => value = null;

  Uri _uri(SupabaseClient client, String user, String key) =>
      Uri.parse('${client.storage.url}/object/${ChatFiles.bucket}/$user/$key');

  Future<http.StreamedResponse> _send(
    SupabaseClient client,
    http.BaseRequest request,
  ) async {
    check();
    request.headers.addAll(client.storage.headers);
    // Supabase supplies the same token-refreshing client to REST and Storage.
    final response = await client.rest.httpClient!.send(request);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.stream.drain<void>();
      throw StorageException(
        'Transfer failed',
        statusCode: '${response.statusCode}',
      );
    }
    return response;
  }

  Stream<List<int>> _count(Stream<List<int>> stream, int? total) async* {
    var bytes = 0;
    await for (final chunk in stream) {
      check();
      bytes += chunk.length;
      if (bytes > ChatFiles.largestFile) {
        throw const StorageException('File too large');
      }
      value = (bytes: bytes, total: total);
      yield chunk;
    }
    check();
  }

  Future<ChatFileShape?> upload(
    SupabaseClient client,
    String user,
    String key,
    File file,
    String mime,
    int size,
  ) async {
    check();
    source = file;
    // Show a cancellable transfer while opening the picked copy. Its actual
    // length below remains authoritative for the HTTP request.
    value = (bytes: 0, total: size > 0 ? size : null);
    final length = await file.length();
    check();
    value = (bytes: 0, total: length);
    final header = BytesBuilder(copy: false);
    final stream = _count(file.openRead(), length).map((chunk) {
      if (mime.startsWith('image/') && header.length < 256 * 1024) {
        header.add(chunk);
      }
      return chunk;
    });
    final request =
        http.AbortableMultipartRequest(
            'POST',
            _uri(client, user, key),
            abortTrigger: _abort.future,
          )
          ..headers['x-upsert'] = 'true'
          ..fields['cacheControl'] = '3600'
          ..files.add(
            http.MultipartFile(
              '',
              stream,
              length,
              filename: 'attachment',
              contentType: http.MediaType.parse(mime),
            ),
          );
    final response = await _send(client, request);
    final receipt = jsonDecode(await response.stream.bytesToString());
    check();
    if (receipt is! Map || receipt['Key'] is! String) {
      throw const StorageException('Missing upload receipt');
    }
    return header.isEmpty ? null : ChatFiles.shapeOf(header.takeBytes());
  }

  Future<void> download(
    SupabaseClient client,
    String user,
    String key,
    Future<void> Function(Stream<List<int>>) consume, {
    int? size,
  }) async {
    value = (bytes: 0, total: size);
    try {
      final response = await _send(
        client,
        http.AbortableRequest(
          'GET',
          _uri(client, user, key),
          abortTrigger: _abort.future,
        ),
      );
      await consume(_count(response.stream, response.contentLength ?? size));
    } finally {
      finish();
      check();
    }
  }
}
