import 'dart:async';
import 'dart:convert';

import 'package:caldo/l10n/strings.dart';
import 'package:caldo/models/project_sources.dart';
import 'package:caldo/screens/project_folder_picker.dart';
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
  final browsable = ProjectFolder.decode(project, [
    for (final row in rows) {...row, 'browse': true},
  ]);

  test('GitHub choices preserve order and deduplicate clone URLs', () {
    const mixed = AgentProject(
      id: 'p',
      name: 'Team',
      sources: [
        app,
        api,
        docs,
        '~/code',
        'git@github.com:Team/App',
        'ssh://git@github.com:22/team/worker.git/',
        'https://github.com/team/other/',
        'https://github.com.example/team/wrong',
      ],
    );
    expect(ProjectSources.githubRepositories(mixed), [
      'team/app',
      'team/worker',
      'team/other',
    ]);
  });

  test('only known matches and unused destinations get automatic actions', () {
    final old = ProjectFolder.decode(project, rows);
    expect(old.first.name, 'app');
    expect(old.first.owner, 'github.com/team');
    expect(old[1].name, 'api');
    expect(old[1].owner, 'gitlab.com/team');
    expect(old.last.name, 'Notes');
    expect(old.first.initial.action, FolderAction.existing);
    expect(old[1].initial, (path: '~/dev/src/api', action: FolderAction.clone));
    expect(old.last.initial.action.allowed, isFalse);
    expect(old.first.withoutBrowser('~/app')?.action, FolderAction.existing);
    expect(old[1].withoutBrowser('~/dev/src/api')?.action, FolderAction.clone);
    expect(old[1].withoutBrowser('~/unknown')?.action, FolderAction.verify);
    expect(browsable[1].withoutBrowser('~/unknown'), isNull);
    final stale = ProjectFolder.decode(project, [
      {...rows.first, 'ready': false, 'matches': []},
      {...rows[1], 'blocked': true},
      rows.last,
    ]);
    expect(stale.first.initial.action, FolderAction.blocked);
    expect(stale[1].initial.action, FolderAction.blocked);
  });

  test('a picker read identifies one source and rejects unrelated replies', () {
    final request = ProjectSources.request(
      project,
      browse: {'source': app, 'path': '~'},
    );
    expect(request['kind'], 'read');
    expect(jsonDecode(request['body'] as String), {
      'project': 'p',
      'sources': project.sources,
      'browse': {'source': app, 'path': '~'},
    });
    final answer = {
      'source': app,
      'path': '/home/user',
      'parent': '/home',
      'children': ['src'],
      'action': 'blocked',
      'suggested': '/home/user/app',
    };
    final listing = FolderListing.decode(app, [answer]);
    expect(listing.choice.action.allowed, isFalse);
    expect(listing.children, ['src']);
    expect(listing.suggested, '/home/user/app');
    for (final invalid in [
      rows.first,
      {...answer, 'source': api},
      {
        ...answer,
        'children': ['../other'],
      },
      {...answer, 'action': 'verify'},
      {...answer, 'action': 'unexpected'},
    ]) {
      expect(() => FolderListing.decode(app, [invalid]), throwsFormatException);
    }
  });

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
            'GET' => {
              'done_at': 'now',
              'files': requests.length == 1
                  ? rows
                  : [
                      {
                        'source': app,
                        'path': '/home/user/app',
                        'parent': '/home/user',
                        'children': ['src'],
                        'action': 'existing',
                      },
                    ],
            },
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
      final listing = await Agents.instance.browseProjectFolder(
        'desk',
        project,
        app,
        '~/app',
      );
      expect(listing.choice, (
        path: '/home/user/app',
        action: FolderAction.existing,
      ));
      expect(requests.last['kind'], 'read');
      expect(requests.last['worker_id'], 'desk');
      expect(jsonDecode(requests.last['body'])['browse'], {
        'source': app,
        'path': '~/app',
      });
    },
  );

  testWidgets(
    'browse and retry a mixed setup without choosing a Git operation',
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
                    folders: browsable,
                    browse: (source, path) async {
                      return switch (path) {
                        '~' => const FolderListing(
                          choice: (
                            path: '/home/user',
                            action: FolderAction.existing,
                          ),
                          parent: '/home',
                          children: ['notes'],
                        ),
                        '/home/user/notes' => FolderListing(
                          choice: (path: path, action: FolderAction.existing),
                          parent: '/home/user',
                          children: [],
                        ),
                        _ => FolderListing(
                          choice: (path: path, action: FolderAction.clone),
                          parent: '/home/user',
                          children: [],
                        ),
                      };
                    },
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
      expect(find.text('Clone'), findsNothing);
      expect(find.text('Use existing'), findsNothing);
      expect(find.text('Already cloned'), findsOneWidget);
      expect(find.text('Will clone on save'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tap(find.text('~/dev/src/api'));
      await tester.enterText(find.byType(TextField), '~/server');
      await tester.pump(const Duration(milliseconds: 450));
      await tap(find.text('Select'));
      await tap(find.text('Choose a folder'));
      await tap(find.text('notes'));
      await tap(find.text('Select'));
      expect(writes, isEmpty);
      await tap(find.byType(FilledButton));
      expect(find.textContaining('Wrong origin'), findsOneWidget);
      await tap(find.byType(FilledButton));
      expect(writes.first, {
        app: {'clone': false, 'path': '~/app'},
        api: {'clone': true, 'path': '~/server'},
        docs: {'clone': false, 'path': '/home/user/notes'},
      });
      expect(writes.last, writes.first);
      expect(find.byType(ProjectFolderDialog), findsNothing);
    },
  );

  testWidgets('ignore stale checks and refuse an unrelated checkout', (
    tester,
  ) async {
    final first = Completer<FolderListing>();
    final reads = <String>[];
    FolderListing result(String path, FolderAction action) => FolderListing(
      choice: (path: path, action: action),
      parent: '/src',
      children: [],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(AppAccent.presets.first),
        localizationsDelegates: const [S.delegate],
        home: Scaffold(
          body: ProjectFolderPicker(
            folder: browsable.first,
            current: browsable.first.initial,
            reserved: const {'/src/taken'},
            browse: (source, path) async {
              reads.add(path);
              if (reads.length == 1) return first.future;
              return result(
                path,
                path == '/src/other'
                    ? FolderAction.blocked
                    : FolderAction.clone,
              );
            },
          ),
        ),
      ),
    );
    bool selectable() =>
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed !=
        null;
    expect(selectable(), isFalse);
    await tester.enterText(find.byType(TextField), '/src/o');
    await tester.enterText(find.byType(TextField), '/src/other');
    await tester.pump(const Duration(milliseconds: 410));
    expect(reads, ['~/app', '/src/other']);
    first.complete(result('/src/app', FolderAction.existing));
    await tester.pumpAndSettle();
    expect(selectable(), isFalse);
    expect(find.textContaining('matching repository'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '/src/taken');
    await tester.pump(const Duration(milliseconds: 410));
    expect(selectable(), isFalse);
    await tester.enterText(find.byType(TextField), '/src/new');
    await tester.pump(const Duration(milliseconds: 410));
    expect(selectable(), isTrue);
    expect(find.text('Will clone on save'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'relative');
    await tester.pump();
    expect(selectable(), isFalse);
  });
}
