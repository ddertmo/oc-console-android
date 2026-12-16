<!-- console-lean-test -->
# OC Console

A small Android app for sending OpenCode tasks from your phone to the private
`ddertmo/opencode-console` GitHub issue — with screenshots — and watching the
result (Working → PR → APK).

Sign-in is token-only and takes under a minute: tap **Make new token**,
tap **Generate token**, copy it, paste it in the app, tap
**Connect with token**. The app then sets itself up automatically
(username, avatar, secure storage, live updates).

## Download

**APK (always latest build):**
https://github.com/ddertmo/oc-console-android/releases/download/apk-latest/OC-Console.apk

Release page:
https://github.com/ddertmo/oc-console-android/releases/tag/apk-latest

Sideload it (debug-signed release build). Android may ask you to allow installs
from your browser/files app.

## Connect (one time, about 1 minute)

1. In OC Console → **Connection**, tap **Make new token**.
   (Or open directly:
   https://github.com/settings/tokens/new?description=OC%20Console&scopes=repo )
2. On GitHub's page the name “OC Console” and the `repo` scope are already
   filled in — just tap **Generate token** at the bottom.
   If it asks about expiration, choose **No expiration** (or the longest option).
3. Copy the token GitHub shows — tap the copy icon. It is shown only once.
4. Back in OC Console, paste it into **GitHub token** and tap
   **Connect with token**.

The app validates the token, loads your GitHub username/avatar, saves the
token only on your phone (Android Keystore secure storage), and starts
watching for bot replies. **Disconnect GitHub** removes it from the phone;
also delete/revoke it on GitHub (Settings → Developer settings → Personal
access tokens) to fully revoke it.

> Previously connected with an older sign-in method? Your saved credential
> was migrated into secure storage automatically. Token sign-in above
> replaces it whenever you paste a new token.

## Use

The app has four bottom tabs:

- **Task** — type the task, attach screenshots, tap **Send to OpenCode**.
  You jump to Status automatically to watch it progress. Switch the
  toggle to **Chat** to talk to the assistant instead: questions,
  explanations and planning in conversation (no code changes, no PR);
  quick-prompt chips are included.
- **Status** — your messages and the bot's replies as chat-style history
  (newest first), with live Working/Done/Failed/Assistant states.
  The **+** button starts a new chat session (a fresh GitHub issue;
  old chats stay saved on GitHub). **Delete** on any
  item (or **Clear** for all) only hides it in this app on this phone —
  GitHub keeps the task, replies, PRs and builds untouched. Done items
  with a pull request show **Merge PR** right here; after merging, build
  progress and the **Download APK** button appear here too.
- **Profile** — your GitHub connection (token) and Disconnect.
- **Menu** — project type preset (**Android / Web / Desktop / Other**),
  target repository dropdown (your repos, no typing), console-issue
  dropdown, command-prefix dropdown (`/oc` by default), auto-merge
  toggle (on by default), a separate **Build repository** dropdown
  (where code/PRs/builds live, e.g. `sonora` — distinct from the target
  console repo), build-tracking dropdowns (installed workflow files,
  release tags and APK files fetched from the build repo),
  **Install workflow** button (adds the matching `.github/workflows/`
  template to the build repo via the GitHub API), show-tutorial-again,
  and clear-history. A short Next/Back tutorial also shows on first
  launch.

Chats are stored on GitHub as console-issue comments, not only on the
phone: the bot keeps working on GitHub's cloud runners while the app is
closed, and reopening the app (or pulling to refresh in Status) reloads
the full history for the same GitHub account. Chat-mode messages
(`/oc [CHAT] …`) are answered by the separate lightweight `chat.yml`
workflow in the private console repo — no clone, no Flutter setup, no
plan/review/builder, no PR, no build; just recent history + one fast
model + reply, usually under a minute — while Task mode keeps the full
plan → review → code → PR flow. There is no
separate app account system — this app is for its owner only. (The bot
backend in the private console repo currently targets Sonora; point the
app at another repo once a console is set up there.)

1. Go to the **Task** tab, type a task (one bug or feature at a time).
2. Tap **Screenshot** to attach up to 3 images — they are uploaded to the private
   console repo, never made public.
3. Tap **Send to OpenCode**.
4. Follow it in the **Status** tab. With auto-merge on (Menu), the PR
   merges itself when the bot finishes and the build is tracked here;
   otherwise tap **Merge PR** in Status. Install the new APK from
   **Download APK** in Status when the build finishes.

## Updates

The app checks GitHub for a newer build on startup (and via
**Menu → Check updates**). If one is available, a banner offers
**Update now**: the arm64 APK (~half the universal size) downloads
inside the app with progress, is verified against its SHA-256, then
the system installer opens. Builds are signed with one stable release
key (from repo Secrets), so updates install over the old app with your
token and history intact.

## How it works

The app is a thin GitHub client. It:

- Validates your token with `GET /user` and stores it in Android
  Keystore-backed secure storage (`flutter_secure_storage`). It is never
  shown in the UI and never logged.
- POSTs a `/oc ...` comment to the console issue (REST API).
- Uploads screenshots as files in the private console repo and puts their raw
  URLs in the comment (the OpenCode workflow downloads them with its own token).
- Polls the issue comments every 20 seconds and renders your messages and
  the bot's replies as history in Status.
- When auto-merge is on, merges finished pull requests via the GitHub API
  and tracks the repository's build workflow run until the release asset
  is downloadable — all without leaving the app.

GitHub Actions does the planning, research, coding, PR, and APK build.

## Testing

CI runs `flutter analyze` (non-blocking) and `flutter test` (mock-HTTP
unit tests for the sign-in helpers) before building the APK.

Manual check on a phone: connect with a token → Connected as @you →
send a task with a screenshot → bot replies appear in Activity →
Disconnect → connect again with a fresh token.

## Build from source

```bash
flutter pub get
flutter build apk --release
```

Pushing to `main` also builds via `.github/workflows/build-apk.yml`
(public build-time defines only; token sign-in needs none of them).

## Credits

- GitHub logo: GitHub, Inc. — used to identify the GitHub service this app talks
  to. Mark rendered from [Simple Icons](https://simpleicons.org) (CC0).
- Built with Flutter, `flutter_secure_storage`, and the public GitHub REST API.

## License

The app source in this repository is provided as-is for personal use.
