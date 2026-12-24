import 'dart:convert';

import 'package:caldo/l10n/strings.dart';
import 'package:caldo/models/project_sources.dart';
import 'package:caldo/screens/project_folders.dart';
import 'package:caldo/services/agents.dart';
import 'package:caldo/theme/app_theme.dart';
import 'package:caldo/widgets/popups.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

void main() {
  const app = 'https://github.com/team/app.git';
  const api = 'git@gitlab.com:team/api.git';
  const docs = 'folder:Notes';
  const project = AgentProject(
    id: 'p',
    name: 'Product',
    sources: [app, api, docs],
  );
  final rows = [
    {
      'source': app,
      'matches': ['~/app'],
      'path': '~/app',
      'ready': true,
      'target': '~/dev/src/app',
    },
    {
      'source': api,
      'matches': [],
      'path': '',
      'ready': false,
      'target': '~/dev/src/api',
    },
    {'source': docs, 'matches': [], 'path': '', 'ready': false},
  ];
  test(
    'multiple repositories and logical names stay portable in chat snapshots',
    () {
      expect(
        ProjectSources.parse(' $app\n$api\n\nNotes\n$app'),
        project.sources,
      );
      expect(
        ProjectSources.parse('ssh://git@gitlab.example:2222/team/api.git'),
        isNotNull,
      );
      expect(Agents.instance.snapshotOf(project)['sources'], project.sources);
      expect(ProjectSources.parse('~/code', previous: ['~/code']), ['~/code']);
      for (final s in [
        '~/code',
        '/home/user/app',
        'https://user:token@host/repo',
        'file:///tmp/x',
        'ext::foo',
        'https://host/app?token=key',
        'https://host/../repo',
      ]) {
        expect(ProjectSources.parse(s), isNull, reason: s);
      }
    },
  );

  test(
    'readiness belongs to this project, worker heartbeat and source set',
    () {
      final now = DateTime.now().toUtc().toIso8601String();
      AgentWorker worker(String stamp, List<String> sources) =>
          AgentWorker.fromJson({
            'id': 'w',
            'name': 'Desktop',
            'seen_at': now,
            'resources': {
              'sampled_at': stamp,
              'project_sources': {'p': sources},
            },
          });
      final ready = worker(now, [docs, api, app]);
      expect(ready.configured(project), isTrue);
      final sampled = DateTime.parse(now).add(const Duration(seconds: 2));
      expect(
        worker(sampled.toIso8601String(), project.sources).configured(project),
        isTrue,
      );
      expect(
        ready.configured(
          const AgentProject(id: 'q', name: 'Other', sources: [app]),
        ),
        isFalse,
      );
      expect(worker(now, [api, app]).configured(project), isFalse);
      expect(
        worker('2024-01-01', project.sources).configured(project),
        isFalse,
      );
    },
  );

  test(
    'an old worker or a partial or reordered reply cannot confirm setup',
    () {
      for (final reply in [
        [
          {'kind': 'user', 'path': 'file'},
        ],
        rows.take(2).toList(),
        rows.reversed.toList(),
      ]) {
        expect(
          () => ProjectFolder.decode(project, reply),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'setup uses a worker request and leaves the shared project untouched',
    () async {
      final requests = <Map>[];
      final client = SupabaseClient(
        'https://example.invalid',
        'anon',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          expect(request.url.pathSegments.last, 'agent_context_asks');
          final data = switch (request.method) {
            'POST' => {'id': 'ask'},
            'GET' => {'done_at': 'now', 'files': rows},
            _ => {},
          };
          if (request.method == 'POST') {
            requests.add(jsonDecode(request.body) as Map);
          }
          return http.Response(
            jsonEncode(data),
            200,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }),
      );
      Agents.instance.clientForTest = client;
      addTearDown(() async {
        Agents.instance.clientForTest = null;
        await client.dispose();
      });
      final plan = await Agents.instance.projectFolders('desk', project);
      expect(plan.map((f) => f.path), ['~/app', '', '']);
      expect(requests.single['worker_id'], 'desk');
      expect(requests.single['kind'], 'read');
      expect(requests.single['path'], 'caldo:project-folders/v1');
      expect(jsonDecode(requests.single['body']), {
        'project': 'p',
        'sources': project.sources,
      });
    },
  );

  testWidgets(
    'choose one clone, keep an existing checkout and retry without losing paths',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final writes = <Map>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(AppAccent.presets.first),
          localizationsDelegates: const [S.delegate],
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppDialog<bool>(
                  context: context,
                  builder: (_) => ProjectFolderDialog(
                    title: 'Product · Desktop',
                    folders: ProjectFolder.decode(project, rows),
                    save: (choices) async {
                      writes.add(choices);
                      if (writes.length == 1) throw StateError('Wrong origin');
                    },
                  ),
                ),
                child: const Text('Setup'),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Setup'));
      await tap(find.text('Cancel'));
      expect(writes, isEmpty);
      await tap(find.text('Setup'));
      expect(find.text('Clone'), findsNWidgets(2));
      await tap(find.text('Clone').last);
      expect(find.text('~/dev/src/api'), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(1), '~/server');
      await tester.enterText(find.byType(TextField).last, '~/notes');
      await tester.pumpAndSettle();
      await tap(find.byType(FilledButton));
      expect(find.textContaining('Wrong origin'), findsOneWidget);
      await tap(find.byType(FilledButton));
      expect(writes.first, {
        app: {'clone': false, 'path': '~/app'},
        api: {'clone': true, 'path': '~/server'},
        docs: {'clone': false, 'path': '~/notes'},
      });
      expect(writes.last, writes.first);
      expect(find.byType(ProjectFolderDialog), findsNothing);
    },
  );
}
