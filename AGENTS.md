# OC Console Android — agent instructions

Flutter Android app (GitHub-logo dark UI) that acts as a phone remote for
OpenCode: it sends `/oc` tasks and `[CHAT]` messages to the private
console repo, shows replies, merges PRs, and tracks builds.
The user is non-technical; keep replies short (PR link + changed files +
≤5-line summary; release **page** links, not direct APK links).

## Commands (CI runs these; heavy builds belong in GitHub Actions)

- `flutter pub get`
- `flutter analyze`
- `flutter test`
- `flutter build apk --release --split-per-abi --build-number=<CI run number>`

Toolchain: Flutter 3.50.2 stable, JDK 17.

## Build / release rules (do not reinvent)

- **Stable signing from GitHub secrets**: `KEYSTORE_BASE64`,
  `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD` decoded in CI to a
  runner-temp `.p12` referenced by `android/keystore.properties`
  (gitignored). Debug signing is only a local fallback. Never commit
  keystores/passwords or tokens.
- **arm64-only split APK** published as `OC-Console.apk` in the rolling
  `apk-latest` release, plus `version.json`
  `{version_name, version_code (= CI run number), apk, abi, sha256, size,
  published_at (UTC ISO), changes (commit subjects since previous last_sha),
  last_sha}`.
- **In-app updater contract**: check `version.json` → download with
  progress → verify SHA-256 (`lib/main.dart`) → native
  `oc_console/installer` channel re-verifies package name, newer
  versionCode, minSdk, and signing certificate before opening the
  system installer. Keep this flow intact when touching updates.
- Token-only GitHub sign-in (no OAuth client setup): token stored via
  `flutter_secure_storage`, never shown or logged. **Target repository**
  is the console inbox (`ddertmo/opencode-console`); **Build repository**
  is where code/PRs/builds live — keep them separate in UI and logic.

## Code map

- `lib/main.dart` — whole app UI/state: token connect, Task/Chat tabs,
  Status history (reloads GitHub comments; Delete/Clear hides locally
  only), chat channels (issues, rename), auto-merge + build tracking,
  project-type presets, workflow-template installer, tutorial, updater.
- `lib/workflow_templates.dart` — installable Android/Web/Desktop/Other
  GitHub Actions workflow templates written via the Contents API.
- Chat tasks send `/oc [CHAT] ...`; code tasks include
  `Build repo: owner/name` and auto-set the console repo's
  `OC_TARGET_REPO_TOKEN` secret (libsodium/PineNaCl sealed box) for
  non-Sonora build repos. Tasks must work with no screenshots attached.
- Send auto-detects the Build repo from task text (explicit
  `Build repo: owner/name`, else a single known repo slug) and switches
  the Menu selection to match. Chat replies may carry a
  `---TASK---`...`---END TASK---` block rendered as a **Send as Task**
  button (`extractTaskPrompt` / `_sendTaskPrompt`); keep that protocol
  in sync with `chat.yml` in the private console repo.
- Tests in `test/`.

## Notes

- Tasks come from the private console bot (or directly from the user);
  bot runs branch `opencode/*` + PR, never push to `main` directly.
- The bot backend (private console repo) currently defaults to Sonora;
  the app-side Build repository choice is what targets other repos.
