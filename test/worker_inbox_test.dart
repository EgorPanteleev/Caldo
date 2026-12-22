import 'dart:async';
import 'dart:convert';

import 'package:caldo/mcp/chat_inbox.dart';
import 'package:caldo/mcp/worker_inbox.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

void main() {
  test(
    'an input wake restores deferred work before claiming or launching',
    () async {
      final events = <String>[];
      final restoring = Completer<void>();
      final restored = Completer<void>();
      final client = SupabaseClient(
        'http://localhost:54321',
        'test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          final endpoint = request.url.pathSegments.last;
          events.add(endpoint);
          final Object body = switch (endpoint) {
            'chat_inbox_open' => true,
            'chat_inbox_schedule' => {'next_at': null},
            'chat_inbox_claim' => <Object>[],
            'chats' => [
              {'id': 'new-chat', 'task_uuid': 'task'},
            ],
            _ => fail('Unexpected request: $endpoint'),
          };
          return http.Response(
            jsonEncode(body),
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(client.dispose);

      final worker = WorkerInbox(
        'worker',
        inbox: ChatInbox(
          'worker',
          apply: (_, _) async => fail('The reader returned no commands.'),
          report: (_, _) async => fail('The reader returned no commands.'),
          log: fail,
        ),
        beforeRead: () async {
          if (!restoring.isCompleted) {
            restoring.complete();
            await restored.future;
          }
          events.add('restored');
        },
        liveChats: () => {'open-chat'},
        revoked: () => false,
        startAsked: (chat, {required task}) async {
          expect((chat, task), ('new-chat', true));
          events.add('start opening');
        },
        startDue: () async {
          events.add('start due');
          return false;
        },
        guard: (action) => action(),
      );

      worker.wakeForInput();
      final round = worker.scan(client, inboxFirst: worker.takeInboxWake());
      await restoring.future;
      expect(events, isEmpty);
      restored.complete();
      await round;

      expect(worker.takeInboxWake(), isFalse);
      expect(events, [
        'restored',
        'chat_inbox_open',
        'chat_inbox_schedule',
        'chat_inbox_claim',
        'chats',
        'start opening',
        'start due',
        'restored',
        'chat_inbox_schedule',
        'chat_inbox_claim',
      ]);
    },
  );
}
