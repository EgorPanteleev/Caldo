# Caldo

Caldo is a local-first calendar and task app for Android and Linux. It has a task schedule, board, and completion log, a calendar, an encrypted vault, and an Agents tab for chats and terminals on the user's own computers. Tasks are organized into groups. Sync is optional.

## Development setup

Git needs read access to the private [Caldo Worker repository](https://github.com/EgorPanteleev/Caldo-Worker) to fetch the pinned Dart dependency. Use Flutter **3.38.6** with Dart **3.10.7**. The Linux app needs the GTK 3 and SQLite development libraries, CMake, Clang, Ninja, and pkg-config. The Linux test suite needs system SQLite, tmux, and working Bubblewrap. Agent tests use stand-ins for Claude and Codex. The Android app uses the Android SDK and Java 17.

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
- `lib/services/sync.dart` and `lib/db/sync_store.dart` carry changed rows between SQLite and Supabase. Task attachments follow the rows that refer to them. Android has a headless Flutter engine for background sync and widget actions.
- [Caldo Worker](https://github.com/EgorPanteleev/Caldo-Worker) provides the standalone Dart MCP server and agent worker. Its package also owns the shared task, sync, and chat contracts. The app pins that package by Git commit, reads durable chat rows from Supabase, and uses Realtime for live updates.
- When signed in, use **Send** as usual in an agent chat without internet. Messages, replies and attachments stay on this device for that server and account, outside backups. Caldo retries in order when the app is open and connected, including after a restart. You can also use **New chat → Create** with a previously loaded worker that supports waiting chats. Create opens the conversation while Caldo checks the selected account and roles in the background. New project folders still need an online setup. A waiting chat still needs **Start now** once connected. Terminal input and worker controls never enter the offline queue. Existing Offline task drafts remain under **All**.
- In **Agents**, search filters loaded chats in the selected project, including folded subchats. With a connection, **Messages** also searches saved user messages and agent replies across that project’s full history. Select an excerpt to jump to the message. Use **More** for older matches.
- Agents saves opened chats and confirmed transcript pages in a separate SQLite cache scoped to the server and account. Reopening shows saved messages immediately, including offline. Older pages are available once loaded on that device. Clearing the app cache removes these copies, and task backups exclude them.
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

The Flutter and SQL compatibility fixtures pin representative v2.31.1 chat and task payloads. The Flutter tests use current app and worker readers. The SQL test exercises the prior enqueue and transcript contract against the current schema under row-level security. These are contract checks. Installed older binaries and live Realtime delivery across versions require separate smoke testing.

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

For changes in the standalone Worker repository, follow its own [local checks](https://github.com/EgorPanteleev/Caldo-Worker#install-on-a-worker-host). Device checks, live push delivery and release packaging require separate setups.

## Backups

**Save a backup** writes a `.caldo` bundle with one consistent SQLite snapshot, portable settings, and locally available attachments. The restore preview lists attachment files included in the bundle, already on the device, or missing. A damaged bundle is rejected before the task database changes. Vault entries remain sealed with the original master password.

Automatic backups continue to write JSON with attachment details. Restore accepts those copies and older JSON backups. Restoring a bundle preserves existing file copies and gives incoming files new identities if their paths conflict.

**Copy from backup** adds groups and tasks to the signed-in account after showing its login, server and the copy scope. First sync the destination account on an installation that belongs to it. Then the copy can be made offline while signed in. Copied rows and bundled attachments within the sync size limit receive new identities. Vault data, completion history, special days, agent assignments and settings stay out of the copy. A completed copy of the same content is recorded locally so retrying it does not duplicate tasks. Restoring a snapshot that removes the copy lets you copy the backup again.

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

The in-app updater verifies the SHA-256 digest published in the official GitHub release asset metadata before extracting the Linux archive. Python 3 and a filesystem that supports Linux atomic directory exchange are needed for self-update. The launcher can recover an interrupted update on the next launch. Caldo keeps the previous bundle and a SQLite snapshot until the candidate opens SQLite and acknowledges its first rendered frame. A failed trial restores both before opening the previous version. Sync, attachment cleanup and automatic backups start after the durable startup confirmation.

Keep the existing `Caldo-linux-x64.tar.gz` asset name and `caldo/` archive root for the first compatible release. The public `caldo` launcher now runs `caldo-bin`. An earlier installed updater can accept this bundle using its existing install path. Rollback and digest verification apply to subsequent updates initiated by the compatible build. Release assets without SHA-256 metadata or the recovery launcher open the official release page for manual download. The SHA-256 metadata binds the download to the asset published on GitHub through the release publisher.

The Linux updater fixtures use temporary bundles and databases.

```sh
caldo-room 3 python3 -B linux/caldo_update_test.py -v
```

With a built Linux bundle, Xvfb, and D-Bus, run the real startup regression. It checks both the rejected and accepted paths with a loopback sync server and temporary application profiles.

```sh
dbus-run-session -- python3 -B linux/caldo_update_startup_test.py build/linux/x64/release/bundle
```

## Rolling out shared contracts

1. Add server fields and functions first, with defaults or fallbacks so the previous app and worker still operate. Exercise a fresh local migration run, the legacy fixture, and any existing-data upgrade affected by the change.
2. Roll the worker out after the compatible schema is available. Keep its old message and state formats readable while phones and desktops update independently.
3. Ship app changes that use the new contract once their dependencies are ready. Gate optional features on capabilities where mixed versions are supported. Retire a legacy path only after the supported clients and workers can use its replacement.

Keep verification local and use test data. Releases and cloud operations use their existing approval process.

### Chat list bandwidth

Apply `20270102022000_chat_list_head.sql` before updating clients to enable smaller refreshes. The app keeps the latest server list in memory for the signed-in account. On refresh, `chat_list_head` returns the ordered IDs of unchanged chats and the full list fields of changed ones. Reopening the app starts with a fresh snapshot. Older servers continue to serve the existing paged reads.

### Offline chat messages

Apply `20270102018000_chat_outbox.sql` before updating the app. The `send_chat_line` RPC records a message key and queues the line in one transaction. Each receipt lives until chat deletion so retrying a lost response cannot repeat a consumed or withdrawn line. Existing workers still read the same inbox.

### Local shell and chat input

With a compatible Linux worker and OpenSSL, Caldo can send shell keys and plain messages to a running program over a direct TLS connection. Discovery runs in the background on the private chat channel. Caldo tries up to six loopback and private IPv4 endpoints in parallel. Only the first socket that matches the advertised certificate gets the one-use ticket. The phone needs a network that permits devices to reach each other. A blocked connection, older worker or pending inbox commands leave delivery on Supabase.

While the Agents tab is visible, the list prepares private connections for up to two live shells on online workers. Opening a prepared shell reuses its connection. The list does not fetch terminal history. If a shell or agent starts after the channel joins, Caldo asks for a fresh connection as soon as the worker reports it running.

During the first 650 ms of joining a shell or discovering a newly running shell, its first key, plain line or resize can wait up to 350 ms for the direct connection. This keeps early typing from cancelling setup. If setup fails or the window expires, the inbox takes over in order. Later keys do not extend the wait.

A worker advertising `resize: true` accepts shell dimensions over the same connection in order with keystrokes. It acknowledges the change after resizing tmux and saves the dimensions in the background. Older workers still receive sizes through the inbox.

Caldo orders local input with queued sends. The terminal merges local output with the same positioned pieces from Realtime and saved history. Live replies use the first copy of each text fragment from the local connection or Realtime. The saved transcript supplies the complete message. If a local acknowledgement is lost, check what reached the program before resending. Caldo never automatically submits that input a second time.

Update the worker and app independently. The local route needs both versions and the existing signed-in connection for setup. Attachments, scheduled sends, startup and other controls continue through Supabase.

### Interactive terminal input

Live shells open with the keyboard connected to the prompt. Type directly and use Tab for completion, the arrows for history or editing, and Enter to run a command. Tap the console to reopen the phone keyboard. The shell uses two rows of shortcuts. The arrow keys follow the inverted T of a PC keyboard, with Up directly above Down. Tap `/` or `-` directly. Tap `<>` for Shift+Tab and more punctuation, then the keyboard icon to switch back. Tab, the arrows and Enter stay in place. Backspace above Enter lets you correct the prompt with the phone keyboard closed. The shell controls what appears on screen, so typing reflects the connection speed and password prompts can hide input.

Choose **⋮ → Command editor** to draft a command, paste multiple lines or attach files. Tap the terminal icon to return to the prompt without sending the draft. Reopening a shell with a saved draft or attachment shows the command field. In the field, Tab and the on-screen arrows hand a plain single line to the prompt once. Multiline drafts, control characters and attachments stay in the field for explicit submission.

Apply `20270102014000_chat_inbox_take.sql` before updating the worker. The new `chat_inbox_take` RPC combines booking promotion and inbox claims. Ready terminals can accept raw keys and plain lines in the response. A run of up to 32 adjacent key rows and 2 KiB can travel together. Controls, retries and lines keep their place. Files and ordinary agent messages still have a separate handoff after preparation.

Apply `20270102020000_chat_stop.sql` to speed up Stop. The app calls `stop_chat_opening` to cancel an unclaimed opening or queue a startup Stop under the same lock. The worker can use the six-argument `chat_inbox_take` to accept a live Stop or interrupt in the claim response. Targeted restart cancellations still check the Start key. Older apps, workers and servers keep the separate requests.

Install the updated worker to enable the combined request and immediate shell Enter. On an older server the worker uses the existing ordered inbox. Apps can update independently. The app combines only adjacent keys still waiting to go out.

### Set up a Linux worker

Follow the [Linux installation steps](https://github.com/EgorPanteleev/Caldo-Worker#install-on-a-worker-host) on a trusted computer with access to the private repository. Open **Caldo Worker** or run `~/.local/bin/caldo-worker setup`.

In Caldo, choose **Connect to worker** on the empty **Agents** tab or in its **⋮** menu. Confirm your Caldo password and tap **Get pairing code**. Enter the username shown in the dialog on your computer. Keep the dialog open while you pair.

- **Bluetooth on Android**. First pair your phone and computer in system Bluetooth settings. In Caldo Worker select **Pair via Bluetooth** or press Enter at the terminal’s code prompt. Select your phone. On Android tap **Pair via Bluetooth**, choose your trusted computer, check the address and tap **Send code**. Only the code travels over Bluetooth. Both devices still need a connection to the same Caldo server. The Linux receiver needs BlueZ, Python dbus and PyGObject.
- **Manual entry**. Type the five groups of characters into Caldo Worker or the terminal. This also works with older workers that support codes.

Choose **Save and start** or finish the console prompts. The computer should appear in **New chat**. To check the service on Linux, run `~/.local/bin/caldo-worker status`. Existing workers can keep using their saved sessions.

Apply `20270102019000_worker_pairing.sql` before using pairing. The phone signs in separately for the worker. The worker receives **full account access**. The private code has 20 random base32 characters, works once and expires in three minutes. The relay stores a lookup digest and an AES-GCM envelope holding the new refresh token. The code never goes to the relay. The worker checks the account name and saves its own session. A new code replaces the previous one. Closing the dialog requests cancellation. To end an established session, run `caldo-worker logout` on the computer. Scoped worker enrollment remains separate.

### Scoped worker API

Scoped worker access is opt-in. The server stores a hash for each enrolled worker. The worker keeps the secret in a private local file and sends it only to the scoped RPCs over HTTPS or to a loopback development server. The owner commands run in a terminal outside agent chats, and print the worker ID only.

1. Apply the additive scoped-worker migrations and install the compatible `caldo-mcp` through the normal release process. Existing unenrolled workers continue on their account sessions.
2. On the worker machine, sign in with the account that owns its existing worker registration. With its watcher stopped, run `caldo-mcp worker-access enroll`. Start the watcher normally. Repeating enrollment rotates the credential.
3. Run `caldo-mcp worker-access revoke` to revoke this worker or `caldo-mcp worker-access revoke WORKER-ID` from another signed-in owner terminal. A revoked worker's scoped calls fail closed. Enroll again and restart the watcher to resume them.

An enrolled worker uses the public project key and its own credential for `scoped_worker_heartbeat`, `scoped_worker_chat` when checking an assignment or waking a chat, and `scoped_worker_save_reply` for finalized plain-text replies within the scoped size limits. Automatic starts check scoped wake access before claiming the chat, so a temporary failure leaves its opening ready for retry. Revocation stops the scan and leaves queued openings ready for re-enrollment. The reply retains its streamed transcript ID. The server allocates and preserves its sequence across retries, sharing the same ordering with account writes while the chat's worker is enrolled. The original `scoped_worker_post_text` API remains available for clients that use its UUID.

The account session still serves these operations:

- `workers` registration and metadata, `chats` discovery, full records and lifecycle updates, `recover_chat`, and task-chat claim and write-back where available.
- `chat_inbox_open`, `chat_inbox_take`, `chat_inbox_schedule`, `chat_inbox_claim`, `chat_inbox_begin`, `chat_inbox_finish`, and the older `chat_in` and `chat_later` queue paths.
- `chat_out` terminal persistence, private Realtime channels, and `chat_items` reads and writes for user input, tools, questions, pictures, edits and replies outside the scope's size or ID limits. Scoped reply denials and retryable failures stay on the scoped path.
- The `chat-files` Storage bucket, `push` notifications, `chat_subscriptions` and `chat_pulls`, agent settings and context (`agent_*` tables), Auth, and account-level MCP tools including `sync_pull`, `sync_push` and `sync_task_transition`.

This rollout narrows the listed requests. The existing account session and Caldo's filesystem Reach still define the trust of a worker running under the same OS user and its agents. Deploy the migrations before offering enrollment. No app upgrade is required for the CLI path.

### Change a chat’s project

Open the chat’s settings and tap **Project**. Pick a project or **None**. The parent chat and every subchat move together, even when you open settings from a subchat. This requires a connection. Running agents pick up the project context after their current turn. Existing workspaces, files and conversation history stay in place. A chat that has yet to start may ask you to set up the destination folders.

Apply `20270102021000_chat_project.sql` before updating the app. The `set_chat_project` function saves the family’s project and queues settings updates together. The existing worker handles those updates.

### Shared project context

Chats and task assignments send a project ID. The worker resolves the current folders when creating a workspace and reads the shared instructions and info at launch. Chat instructions and notes remain separate. Deleting a project freezes one read-only copy of its last shared context for the remaining chats. Moving or deleting the last chat releases that copy.

For rollout, upgrade **every worker first** to a version that resolves folders by project ID. Then apply `20270102023000_edit_project_info.sql` and `20270102024000_shared_project_context.sql` in order before distributing the app. Older workers depend on embedded folder choices. The second migration removes embedded snapshots from linked chats and preserves already detached snapshots in owner-scoped archives. Back up the database before migrating if historical per-chat copies are needed.

Agents can edit an exact passage with `update_project_info`. The server checks it against the current text under a row lock. For a conflict, read `project_info` again, then reapply the relevant edit. Whole replacements require the version read. Project history retains the last 20 entries.

### Project repositories and worker folders

Update the worker on each computer before using portable sources. Open **Agents → ⋮ → Projects** or use **Edit projects** in the desktop sidebar. Choose a project and enter one Git clone URL per line (HTTPS, SSH or `git@host:group/repo.git`). For a non-Git folder enter a name such as `Notes`. Keep credentials in the computer's Git or SSH configuration.

Save the project. On the first chat or task start on each computer, review **Project folders**. Tap a path to browse folders on that computer or enter an absolute path or one starting with `~/`. **Already cloned** means Caldo found a matching checkout. **Will clone on save** marks an unused path. Only Save starts a clone. For named folders, select an existing directory. Browsing requires an updated worker. Older workers can check pasted paths on Save and clone to their suggested destinations. Review or change these choices later in **Edit project → Folders on each computer**. A Git checkout needs a matching `origin` and a commit to start from. New chats get separate worktrees. Non-Git folders are shared directly.

Older projects keep their paths. To make one portable, open its computer in the project editor, choose **Use URL** for an existing checkout and save. Other workers reuse their verified matching checkouts. Replace old non-Git paths with names and choose the folders on each computer. Existing chats keep their original workspaces.

The app uses the owner-scoped `agent_context_asks` channel for setup and reads readiness from `workers.resources.project_sources`. No new SQL migration is required.

### Pull request subscriptions

Update the worker first. In a chat’s subscriptions, choose **All GitHub repositories in this project** to follow the current project, including repositories added later. Choose a listed GitHub repository or enter an owner/name to follow just one. A role can apply the same choice to each chat’s own project.

Older workers saved automatic chat subscriptions as a single repository. To expand one, edit it and choose **All GitHub repositories in this project**. Changing the selection starts tracking from the time you save it.

### Task assignment and answer write-back

Apply `20270102008000_task_agent_handoff.sql` before updating the worker and app. The new app uses a local SQLite dispatch queue. Requests stay queued if the server RPC is unavailable. A definitive destination rejection leaves a failed chat and frees the task for reassignment. The updated worker retries checkpointed reports using a stable ID. Assignments from older clients use the same server ordering and recorded reports. Workers fall back to task sync on servers that have yet to add the report RPC.

### Unread messages across devices

Apply `20270102015000_chat_reads.sql` before shipping the app. Update Caldo on both devices and sign in to the same account. Reading part of a chat on either device leaves the replies below the visible messages unread on both. Reading a chat preserves its position in the chat list.

Caldo keeps the furthest read position for each chat. Each device contributes its existing positions as the chats load and retries unsent progress when the list refreshes. For chats never opened, the first device to sync supplies the date when counting began. Older servers keep device-local counts until upgraded.

### Editing and deleting messages before Start

Apply `20270102013000_chat_queued_edits.sql` before shipping the app. In a chat waiting for Start, tap a message and choose **Edit**. The opening still uses its task editor. Later messages update the queued text or caption in place. If the worker has claimed the chat or another device has changed the message, the editor keeps the unsaved text.

Apply `20270102016000_chat_queued_deletion.sql` before shipping selection for queued messages. Hold a message to select it. Tap more messages to include them, then choose **Copy**, **Reply** or **Delete**. Confirming deletion withdraws the selected opening and queued messages together. If the worker claimed the chat or another device edited a selected message, the deletion fails without removing any of them. A linked task keeps its details when you delete the instructions.

Apply `20270102017000_chat_tool_deletion.sql` before shipping tool selection. Tap **Ran N tools** to see details or hold it to select the entire run as one message. Copy and Reply use the summary. Deleting a finished run removes all its tool and thinking rows from the chat. It does not undo the actions the tools took.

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

The scheduler receives aggregate counts only. A failed deletion remains eligible unless a task re-attaches the file. The function uses the Storage API so the Storage service owns the bytes and metadata. To stop the sweep, unschedule the job. The migration itself installs no job and deletes no files.
