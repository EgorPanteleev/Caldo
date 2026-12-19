# Caldo

Caldo is a local-first calendar and task app for Android and Linux. It has a task schedule, board, and completion log, a calendar, an encrypted vault, and an Agents tab for chats and terminals on the user's own computers. Tasks are organized into groups. Sync is optional.

## Development setup

Use Flutter **3.38.6** with Dart **3.10.7**. The Linux app needs the GTK 3 and SQLite development libraries, CMake, Clang, Ninja, and pkg-config. The Linux test suite needs system SQLite, tmux, and working Bubblewrap. Agent tests use stand-ins for Claude and Codex. The Android app uses the Android SDK and Java 17.

```sh
flutter pub get --enforce-lockfile
flutter run -d linux
flutter devices
flutter run -d DEVICE_ID  # Use the Android device ID from flutter devices.
```

Android debug builds run without Firebase configuration or a release signing key. Debug builds without Firebase omit push support. A Linux release bundle can be built with `flutter build linux --release` and started with `build/linux/x64/release/bundle/caldo`. The bundle's `install.sh` installs under the user's home directory. Linux reminders require Caldo to be running.

On the shared Caldo development machine, run builds through `caldo-room 4`, test suites and local databases through `caldo-room 3`, and analysis through `caldo-room 1`.

## Architecture

- The Flutter app uses Provider for view state. `lib/db` owns the device's SQLite schema and queries. Tasks, groups, completions, vault records, and special days are available offline.
- `lib/services/sync.dart` and `lib/db/sync_store.dart` carry changed rows between SQLite and Supabase. Task attachments follow the rows that refer to them. Android has a headless Flutter engine for background sync and widget actions.
- `lib/mcp` and `bin/caldo_mcp.dart` provide the Dart MCP server and agent worker. The worker runs Claude, Codex, or terminal sessions on the user's computer. The Agents tab reads durable chat rows from Supabase and uses Realtime for live updates.
- `supabase/migrations` defines the server schema and access policies. `supabase/tests` exercises them with pgTAP. The Android bridge lives under `android/app/src/main/kotlin`. The Linux runner and platform services live in `linux` and `lib/services/desktop.dart`.

## Verification

Run the same Flutter checks as the repository workflow from the project root.
On Ubuntu 24.04 the hosted workflow loads Ubuntu's `bwrap-userns-restrict` AppArmor profile before checking the sandbox as the runner user.

```sh
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub --enable-impeller
TZ=Europe/Berlin flutter test --no-pub test/dst_test.dart
```

Run SQL tests with Docker and Supabase CLI **3.1.0**. Start from a fresh local project so all migrations run. The default local project ID is `caldo`. If it is already in use, use an isolated copy with a different project ID and local ports.

```sh
supabase db start
supabase test db
supabase stop
```

The Flutter and SQL compatibility fixtures pin representative v2.31.1 chat and task payloads. The Flutter tests use current app and worker readers. The SQL test exercises the prior enqueue and transcript contract against the current schema under row-level security. These are contract checks. Installed older binaries and live Realtime delivery across versions require separate smoke testing.

The Android job runs the foreground/headless engine handoff fixture. With the Android SDK configured and Flutter dependencies installed, prepare the Gradle wrapper and run the focused JVM check.

```sh
flutter build apk --debug --config-only --no-pub
cd android
./gradlew --no-daemon :app:testDebugUnitTest --tests com.igor.caldo.SyncEnginesTest
./gradlew --stop
```

The JVM test covers engine coordination. WorkManager on a physical device, real push delivery, APK installation, and release packaging are outside the CI checks.

## Backups

**Save a backup** writes a `.caldo` bundle with one consistent SQLite snapshot, portable settings, and locally available attachments. The restore preview lists attachment files included in the bundle, already on the device, or missing. A damaged bundle is rejected before the task database changes. Vault entries remain sealed with the original master password.

Automatic backups continue to write JSON with attachment details. Restore accepts those copies and older JSON backups. Restoring a bundle preserves existing file copies and gives incoming files new identities if their paths conflict.

## Linux updater

The in-app updater verifies the SHA-256 digest published in the official GitHub release asset metadata before extracting the Linux archive. Python 3 and a filesystem that supports Linux atomic directory exchange are needed for self-update. The launcher can recover an interrupted update on the next launch. Caldo keeps the previous bundle and a SQLite snapshot until the candidate opens SQLite and acknowledges its first rendered frame. A failed trial restores both before opening the previous version. Sync, attachment cleanup and automatic backups start after the durable startup confirmation.

Keep the existing `Caldo-linux-x64.tar.gz` asset name and `caldo/` archive root for the first compatible release. The public `caldo` launcher now runs `caldo-bin`. An earlier installed updater can accept this bundle using its existing install path. Rollback and digest verification apply to subsequent updates initiated by the compatible build. Release assets without SHA-256 metadata or the recovery launcher open the official release page for manual download. The SHA-256 metadata binds the download to the asset published on GitHub through the official release API.

The Linux updater fixtures use temporary bundles and databases.

```sh
python3 -B linux/caldo_update_test.py -v
```

With a built Linux bundle, Xvfb, and D-Bus, run the real startup regression. It checks both the rejected and accepted paths with a loopback sync server and temporary application profiles.

```sh
dbus-run-session -- python3 -B linux/caldo_update_startup_test.py build/linux/x64/release/bundle
```

## Rolling out shared contracts

1. Add server fields and functions first, with defaults or fallbacks so the previous app and worker still operate. Exercise a fresh local migration run, the legacy fixture, and any existing-data upgrade affected by the change.
2. Roll the worker out after the compatible schema is available. Keep its old message and state formats readable while phones and desktops update independently.
3. Ship app changes that use the new contract once their dependencies are ready. Gate optional features on capabilities where mixed versions are supported. Retire a legacy path only after the supported clients and workers can use its replacement.

The verification workflow uses hosted runners, local containers, and no production credentials. Releases and cloud operations use their existing approval process.

### Scoped worker API

The database can issue a separate credential for an already registered worker. The account owner calls `issue_worker_credential(p_worker)` with its authenticated client and hands the returned secret to the worker. Issuing again rotates the secret. `revoke_worker_credential(p_worker)` or deleting the worker invalidates it. The server stores its hash and returns the plaintext only at issuance.

A scoped process uses the project's public API key with no user session. It sends its credential as `p_token` in the RPC body over HTTPS and keeps it out of logs. This slice exposes three operations:

- `scoped_worker_heartbeat(p_token)` updates the credential's worker and returns its ID.
- `scoped_worker_chat(p_token, p_chat)` returns the ID, mode and state of an assigned chat.
- `scoped_worker_post_text(p_token, p_chat, p_item, p_text)` appends a final reply and returns its transcript sequence. Reuse the same UUID in `p_item` when retrying the same reply.

Deploy the additive migration before offering credentials. The shipped app and `caldo-mcp watch` continue using their existing account session. A scoped worker client still needs registration and settings, chat discovery and state transitions, inbox claim and acknowledgement, terminal and streaming output, attachment access, and any project, task or notification operations it needs. Keep those operations and credential provisioning in the trusted account process until their scoped replacements exist. Switch each chat to one transcript writer when enabling scoped posting. Caldo's filesystem Reach is enforced separately.

### Task assignment and answer write-back

Apply `20270102005000_task_agent_handoff.sql` before updating the worker and app. The new app uses a local SQLite dispatch queue. Requests stay queued if the server RPC is unavailable. A definitive destination rejection leaves a failed chat and frees the task for reassignment. The updated worker retries checkpointed reports using a stable ID. Assignments from older clients use the same server ordering and recorded reports. Workers fall back to task sync on servers that have yet to add the report RPC.

### Cloud attachment retention

Caldo tracks attachments from the server's accepted task rows. A full day of grace starts when the last task reference goes away. An upload with no reference gets a day from upload, and a pre-migration orphan gets a day from migration. Undo and re-attach remove the cleanup candidate. The Storage write rechecks eligibility under the account's sync lock. If the file has already been removed at the end of grace, a device that still has the bytes can upload it again.

The first migration supports the normal server-first release. The shipped app can still delete its own cloud files and then call `delete_account`. The new app uses that same flow on older servers. With the new server, confirmation pauses uploads, binds a short-lived deletion proof to the signed-in session and specific Storage requests, and checks that all cloud files are gone before finalizing account deletion. Upload pause alone grants no deletion rights. Scheduled cleanup uses a service credential and always rechecks retention when deleting.

The compatible stage still accepts the old owner-only bulk DELETE. Builds that predate #436 used this same call for their snapshot sweep. Retire proofless owner deletes and the legacy account-deletion path in a separately approved rollout after the handshake has shipped. Until then, the retention guarantee applies to scheduled cleanup, and #436 protects supported clients from snapshot-driven deletes.

After the approved migration and deployment of the `attachment-cleanup` Edge Function, give the function a dedicated `ATTACHMENT_CLEANUP_SECRET`. Schedule an HTTP POST to `/functions/v1/attachment-cleanup` with that secret as a bearer token. For Supabase Cron, enable Cron and `pg_net`, and store the project URL and the matching cleanup secret in Vault as `caldo_project_url` and `caldo_attachment_cleanup_secret`. An example job runs every 15 minutes.

```sql
select cron.schedule('caldo-attachment-cleanup', '*/15 * * * *', $job$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets
            where name = 'caldo_project_url') || '/functions/v1/attachment-cleanup',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || (select decrypted_secret from vault.decrypted_secrets
                                     where name = 'caldo_attachment_cleanup_secret')),
    timeout_milliseconds := 60000
  );
$job$);
```

The scheduler receives aggregate counts only. A failed deletion remains eligible unless a task re-attaches the file. The function uses the Storage API so the Storage service owns the bytes and metadata. To stop the sweep, unschedule the job. The migration itself installs no job and deletes no files. The function tests run locally with `deno test supabase/functions/attachment-cleanup/sweep_test.ts`.
