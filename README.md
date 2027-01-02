# Caldo

Caldo is a local-first calendar and task app for Android and Linux. It has a schedule, board, completion log, calendar and encrypted vault. Tasks are organized into groups. Caldo keeps its data on this device. Use file backups to transfer it to another device.

## Development setup

Use Flutter **3.38.6** with Dart **3.10.7**. The Linux app needs GTK 3 and SQLite development libraries, CMake, Clang, Ninja and pkg-config. Tests use system SQLite. The Android app uses the Android SDK and Java 17.

```sh
flutter pub get --enforce-lockfile
flutter run -d linux
flutter devices
flutter run -d DEVICE_ID  # Use the Android device ID from flutter devices.
```

Android debug builds run without Firebase configuration or a release signing key. Debug builds without Firebase omit push support. A Linux release bundle can be built with `flutter build linux --release` and started with `build/linux/x64/release/bundle/caldo`. The bundle's `install.sh` installs under the user's home directory. Linux reminders require Caldo to be running.

On the shared Caldo development machine, run builds through `caldo-room 4`, test suites and local databases through `caldo-room 3`, and analysis through `caldo-room 1`. The wrapper defaults `TMPDIR` to disk-backed `/var/tmp` so scratch files from interrupted commands stay off RAM-backed `/tmp`.

## Architecture

- The Flutter app uses Provider for view state. `lib/db` owns the device's SQLite schema and queries. Tasks, groups, completions, vault records, and special days are available offline.
- **Settings → Account** uses Supabase Auth for password sign-in, joining by invite, session renewal and sign-out. The foreground engine restores the saved login after startup or Linux trial acceptance. A saved server override still selects the authentication endpoint.
- `Account.syncEnabled` keeps tasks, Vault records and attachments local even after sign-in. Caldo leaves the sync server unbound, skips Realtime and keeps account copies and shared account deletion unavailable. Android cancels periodic sync and acknowledges queued jobs without connecting. Widget actions and time-zone changes still run locally.
- Sync adapters and database metadata remain for compatibility tests. GitHub update checks and Firebase release announcements are independent of authentication.
- Task models, civil dates and the sync protocol live in this repository. Caldo builds with public packages. The original task and sync contracts came from the parent of commit `be33b626` in this repository.
- Chats, terminals and worker setup have moved to Chagen. Caldo no longer creates assignments, dispatches tasks or handles chat pushes. Android still handles release announcements. Chagen maintains the chat push Edge Function.
- Upgrading retains local chat caches, drafts and pending messages on disk. Caldo protects queued attachments during cleanup and leaves messages unsent. These local files stay outside task backups. No automatic transfer to Chagen takes place. An old Agents start screen falls back to the first visible screen.
- Chagen and older Caldo builds can still use the shared backend. **Deleting a shared account there removes server data for both apps.** Upgrading Caldo leaves the server data untouched.
- `supabase/migrations` defines the server schema and access policies. `supabase/tests` exercises them with pgTAP. The Android bridge lives under `android/app/src/main/kotlin`. The Linux runner and platform services live in `linux` and `lib/services/desktop.dart`.

## Verification

Before committing, run analysis and the tests for your changes. After **each merge**, the reviewer runs the full set below locally in a separate worktree at the exact merged commit. Record the commit and results, including any failed or blocked checks. GitHub handles release announcements separately.

### Flutter and calendar

Run the whole Flutter suite with Impeller, then repeat the date tests in each supported test zone.

```sh
caldo-room 1 flutter pub get --enforce-lockfile
caldo-room 1 flutter analyze --no-pub
caldo-room 3 flutter test --no-pub --enable-impeller
TZ=Europe/Berlin caldo-room 3 flutter test --no-pub test/dst_test.dart test/civil_dates_test.dart
for zone in America/Los_Angeles Pacific/Apia Pacific/Kiritimati; do
  TZ="$zone" caldo-room 3 flutter test --no-pub test/civil_dates_test.dart
done
```

### Database and Edge Functions

Use Docker and Supabase CLI **3.1.0** with a fresh local project so all migrations run. If another project is running, use an isolated copy with a different project ID and local ports. Stop only the database you started, including on failure. Deno **2.9.8** runs the Edge Function tests with stand-ins for the Supabase API.

```sh
caldo-room 3 supabase start -x imgproxy
caldo-room 3 supabase test db
supabase stop
caldo-room 3 deno test supabase/functions
```

The Flutter compatibility fixture checks v2.31.1 task rows. SQL fixtures retain the earlier chat, task and transcript contracts under row-level security so older clients can keep using the shared backend. Keep the migration chain intact. Use separate smoke tests for installed older binaries and live Realtime delivery.

To check the provider account upgrade, use a disposable local database migrated through `20270102025000`. Run `caldo-room 3 psql "$LOCAL_TEST_DATABASE_URL" -X -f supabase/fixtures/agent_identities_upgrade.sql`. The fixture seeds legacy logins, applies the real migration and rolls back the transaction.

### Android

With the Android SDK and Java 17 configured, prepare the debug build and run the JVM suite. Stop Gradle even if tests fail.

```sh
caldo-room 4 flutter build apk --debug --config-only --no-pub
(cd android && caldo-room 4 ./gradlew --no-daemon :app:testDebugUnitTest)
(cd android && ./gradlew --stop)
```

### Linux and release tooling

Run the updater and publisher tests and exercise the GTK title bar under Xvfb. The native test needs GTK 3 development headers, Xvfb and xauth.

```sh
caldo-room 3 python3 -B linux/caldo_update_test.py -v
caldo-room 3 python3 -B -m unittest discover -s tool/releases -p '*_test.py'
(
scratch=$(mktemp -d) || exit 1
caldo-room 4 c++ -std=c++14 -Wall -Werror $(pkg-config --cflags gtk+-3.0) \
  linux/runner/window_title_bar.cc linux/runner/window_title_bar_test.cc \
  $(pkg-config --libs gtk+-3.0) -o "$scratch/title-bar-test" &&
NO_AT_BRIDGE=1 GSETTINGS_BACKEND=memory GDK_BACKEND=x11 GTK_THEME=Adwaita \
  caldo-room 3 xvfb-run -a "$scratch/title-bar-test"
result=$?
rm -- "$scratch/title-bar-test"
rmdir -- "$scratch"
exit "$result"
)
```

Device checks, live release notifications and release packaging require separate setups.

## Backups

**Save a backup** writes a `.caldo` bundle with one consistent SQLite snapshot, portable settings, and locally available attachments. The restore preview lists attachment files included in the bundle, already on the device, or missing. A damaged bundle is rejected before the task database changes. Vault entries remain sealed with the original master password.

Automatic backups continue to write JSON with attachment details. Restore accepts those copies and older JSON backups. Restoring a bundle preserves existing file copies and gives incoming files new identities if their paths conflict.

## Update announcements

Publishing a stable GitHub release runs **Announce release**. The workflow retains the current Android and Linux offers in Firebase Realtime Database and sends Android a push when its available versions change. Caldo listens while visible and receives the latest announcement on reconnect. The publisher keeps the latest release for each asset even when newer releases ship for other platforms. Each push carries the catalog revision so Android can distinguish a delayed catalog from a later withdrawal. Installers download the APK and Linux archive from GitHub.

For a file added after publication, use `tool/releases/upload_asset.sh vX.Y.Z path/to/Caldo-linux-x64.tar.gz`. It uploads the attachment then dispatches **Announce release**. The same workflow reconciles every 30 minutes once configured, so uploads made directly on GitHub are picked up too. It records Android pushes separately from the catalog so a failed push can be retried without rewriting the catalog.

Builds keep the GitHub checker unless built with an explicit announcement URL. Set up and verify the service with a pilot before passing that URL to release builds.

1. Create a dedicated Realtime Database in project `caldo-87b60` and apply [the release database rules](tool/releases/database.rules.json). The stream URL is the database's HTTPS root plus `/updates/v1.json`.
2. Configure [Workload Identity Federation](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-google-cloud-platform) for a dedicated publisher service account. Restrict its trust to the Caldo repository's immutable repository ID and `.github/workflows/announce-release.yml` on release events, scheduled runs, or manual runs from `master`. Give the publisher the Realtime Database and FCM roles `roles/firebasedatabase.admin` and `roles/firebasecloudmessaging.admin`. [Firebase IAM roles](https://firebase.google.com/docs/projects/iam/roles-predefined-product)
3. Before seeding, run a Firebase-enabled Android pilot with notifications allowed and `--dart-define=CALDO_RELEASE_STREAM=<stream URL>`. Use an installed version below the current compatible release. Open it once to subscribe to Android push, then background it.
4. Set repository variables `CALDO_RELEASE_DATABASE` to the database root URL, `CALDO_RELEASE_IDENTITY_PROVIDER` to the Workload Identity Provider resource name, and `CALDO_RELEASE_SERVICE_ACCOUNT` to the publisher service account email. Run **Announce release** from `master` to seed the catalog. Verify that the backgrounded pilot receives the notification and that opening the app receives the retained catalog. Use the same Dart define for the Linux pilot and verify that it offers its latest compatible archive.
5. After verification, pass the same Dart define to both release builds. The preceding app version will find the first push-enabled build through the GitHub checker. Omitting the define in future builds selects the GitHub checker again.

The publisher tests exercise release selection, platform fallback, and write-before-push ordering.

```sh
caldo-room 3 python3 -B -m unittest discover -s tool/releases -p '*_test.py'
```

## Linux updater

The in-app updater verifies the SHA-256 digest published in the official GitHub release asset metadata before extracting the Linux archive. Python 3 and a filesystem that supports Linux atomic directory exchange are needed for self-update. The launcher can recover an interrupted update on the next launch. Caldo keeps the previous bundle and a SQLite snapshot until the candidate opens SQLite and acknowledges its first rendered frame. A failed trial restores both before opening the previous version. Login restoration, attachment cleanup and automatic backups start after the durable startup confirmation.

Keep the existing `Caldo-linux-x64.tar.gz` asset name and `caldo/` archive root for the first compatible release. The public `caldo` launcher now runs `caldo-bin`. An earlier installed updater can accept this bundle using its existing install path. Rollback and digest verification apply to subsequent updates initiated by the compatible build. Release assets without SHA-256 metadata or the recovery launcher open the official release page for manual download. The SHA-256 metadata binds the download to the asset published on GitHub through the release publisher.

The Linux updater fixtures use temporary bundles and databases.

```sh
caldo-room 3 python3 -B linux/caldo_update_test.py -v
```

With a built Linux bundle, Xvfb, and D-Bus, run the real startup regression. It verifies that both rejected and accepted trials keep pending edits and attachments local without contacting the loopback server while the saved login is still valid.

```sh
caldo-room 4 dbus-run-session -- python3 -B linux/caldo_update_startup_test.py build/linux/x64/release/bundle
```

## Rolling out shared contracts

1. Add server fields and functions first, with defaults or fallbacks so earlier clients still operate. Exercise a fresh local migration run, the legacy fixture and any existing-data upgrade affected by the change.
2. Ship app changes once their dependencies are ready. Keep legacy paths until all supported clients can use their replacements.

Keep verification local and use test data. Releases and cloud operations use their existing approval process.

### Shared project context

The migration chain includes the shared backend for earlier Caldo clients and Chagen. Before applying `20270102023000_edit_project_info.sql` and `20270102024000_shared_project_context.sql` in order, upgrade every worker to resolve projects by ID. The latter migration removes embedded snapshots from linked chats and archives detached snapshots. Back up the database first if historical per-chat copies are needed.

### Chagen transcript refreshes

Apply `20270102025000_chat_item_page.sql` before updating Chagen to enable compact transcript reads. This adds a read-only RPC. Existing clients keep using `chat_items` directly.

### Provider accounts on several workers

Apply `20270102026000_agent_identities.sql` before enabling worker assignments. Upgrade both workers before sharing a Codex login. Each existing `agent_accounts` row gets a separate `agent_identities` row even when emails match. The login ID still selects a worker-local CLI folder and remains the value of `chats.account`. Profile names follow the identity, while sign-in state and usage stay on each login. Identity rows survive removal of their last worker. Apply `20270102028000_remove_agent_identity.sql` to let owners explicitly remove unassigned identities. The login foreign key blocks deletion while any worker still uses the identity.

Only ready logins contribute email and plan during migration. The original login retains its fields in every state. For transfer discovery select `id,user_id,identity_id,source_id,target_id,source_key,target_key,expires_at,delivered`. The source sends when `delivered` is false. When true, the target can call `take_agent_account_transfer`. Direct reads of `envelope` and wildcard reads fail even for the owner.

- `set_agent_account_worker` assigns an extra login for local sign-in by default. Removing a referenced login fails until its chats have been moved or removed. Sign out a main login through its worker.
- `link_agent_account` explicitly links a ready login with a matching provider and normalized email. Signing out of a main CLI or switching its email detaches the main slot from the shared identity.
- Passing a ready Codex login as `p_source` starts a five-minute transfer to a new signed-out login. Both workers must advertise transfer support and register distinct 32-byte public keys. Claude uses its own sign-in flow on each worker.

The signed-in owner authorizes assignments and registers public keys. The database cannot authenticate a physical worker independently of this shared session. Workers keep private keys locally, authenticate the grant metadata with the ciphertext and verify the provider login before reporting it ready. Never put plaintext login material in an identity or envelope. Only `deliver_agent_account_transfer` can set the envelope, once. `take_agent_account_transfer` consumes it atomically. Both recheck ownership, login state, worker capabilities, pinned keys and expiry. Expired grants disappear from owner reads and are pruned on the owner's next transfer. Removing a binding or rotating a key cancels pending delivery. Revoking a grant cannot recall a login already imported by a worker.

### Agent-created subchats

Apply `20270102027000_start_agent_subchat.sql` before updating either worker. The `start_agent_subchat` RPC locks the parent and selected roles while checking permissions and creating the child. Existing clients can continue creating chats in the app.

Apply `20270102029000_delete_agent_subchat.sql` before updating workers for subchat deletion. Only children started through `start_agent_subchat` after this migration are marked as agent-created. The `delete_agent_subchat` RPC permits any direct child in Full and only marked direct children in other modes. Deletion cascades to all descendants.

### Pending message edits

Apply `20270102030000_chat_live_queued_edits.sql` before enabling edits to messages awaiting delivery in active chats. `edit_live_queued_message` updates the inbox and automatic title together. Existing clients keep using `edit_queued_message` before Start.

Apply `20270102031000_chat_message_search.sql` for Chagen’s indexed message search. Allow a maintenance window for the initial index builds on `chat_items` because they block writes. Existing clients can keep reading the table directly.

Apply `20270102032000_chat_start.sql` before shipping Chagen’s faster Start. The server can accept Start while messages are in flight and release the waiting chat when all original sends arrive within five minutes. Stop cancels a pending request. Replaying a saved message cannot complete it. Older servers require the app to stay open through delivery and Start.

### Cloud attachment retention

Older connected Caldo clients track attachments from the server's accepted task rows. A full day of grace starts when the last task reference goes away. An upload with no reference gets a day from upload, and a pre-migration orphan gets a day from migration. Undo and re-attach remove the cleanup candidate. The Storage write rechecks eligibility under the account's sync lock. If the file has already been removed at the end of grace, a device that still has the bytes can upload it again.

The first migration supports the normal server-first release. Legacy clients can still delete their own cloud files and then call `delete_account`. Clients with the deletion handshake use that same flow on older servers. With the new server, confirmation pauses uploads, binds a short-lived deletion proof to the signed-in session and specific Storage requests, and checks that all cloud files are gone before finalizing account deletion. Upload pause alone grants no deletion rights. Scheduled cleanup uses a service credential and always rechecks retention when deleting.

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

The scheduler receives aggregate counts only. A failed deletion remains eligible unless a task re-attaches the file. The function uses the Storage API so the Storage service owns the bytes and metadata. To stop the sweep, unschedule the job. The migration itself installs no job and deletes no files.
