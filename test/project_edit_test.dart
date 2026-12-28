import 'dart:convert';

import 'package:caldo/services/agents.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final agents = Agents.instance;
  const original = AgentProject(
    id: 'p',
    name: 'App',
    context: 'Old',
    version: 3,
  );
  const latest = {'id': 'p', 'name': 'App', 'context': 'New', 'version': 4};

  void connect(MockClient transport) {
    final client = SupabaseClient(
      'https://example.invalid',
      'test',
      httpClient: transport,
    );
    agents
      ..clientForTest = client
      ..projects = [original];
    addTearDown(() async {
      agents
        ..clientForTest = null
        ..projects = [];
      await client.dispose();
    });
  }

  test('an open editor cannot overwrite a newer agent edit', () async {
    final methods = <String>[];
    connect(
      MockClient((request) async {
        methods.add(request.method);
        expect(request.url.queryParameters['id'], 'eq.p');
        if (request.method == 'PATCH') {
          expect(request.url.queryParameters['version'], 'eq.3');
          expect(jsonDecode(request.body), {
            'context': 'Edited',
            'changed_by': 'app',
          });
          return http.Response('[]', 200, request: request);
        }
        return http.Response(jsonEncode([latest]), 200, request: request);
      }),
    );
    await expectLater(
      agents.setProjectInfo(original, 'Edited'),
      throwsStateError,
    );
    expect(methods, ['PATCH', 'GET']);
    expect(agents.project('p')!.context, 'New');
  });

  test('changing a name does not resend the original context', () async {
    connect(
      MockClient((request) async {
        expect(request.method, 'PATCH');
        expect(request.url.queryParameters.containsKey('version'), isFalse);
        final fields = jsonDecode(request.body) as Map;
        expect(fields.containsKey('context'), isFalse);
        expect(fields.containsKey('instructions'), isFalse);
        return http.Response(
          jsonEncode([
            {...latest, ...fields},
          ]),
          200,
          request: request,
        );
      }),
    );
    final saved = await agents.saveProject(
      original: original,
      name: 'Renamed',
      context: original.context,
    );
    expect(saved.name, 'Renamed');
    expect(saved.context, 'New');
    expect(saved.version, 4);
  });
}
