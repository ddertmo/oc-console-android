# OC Console

A small Android app for sending OpenCode tasks from your phone to the private
`ddertmo/opencode-console` GitHub issue — with screenshots — and watching the
result (Working → PR → APK).

No GitHub token to create or paste: tap **Connect GitHub**, enter a one-time
code on GitHub, approve, and you're connected.

## Download

**APK (always latest build):**
https://github.com/ddertmo/oc-console-android/releases/download/apk-latest/OC-Console.apk

Release page:
https://github.com/ddertmo/oc-console-android/releases/tag/apk-latest

Sideload it (debug-signed release build). Android may ask you to allow installs
from your browser/files app.

## Use

1. Open **OC Console** → **Connection** → tap **Connect GitHub**.
2. Tap **Copy code**, then **Open GitHub to authorize**.
3. Enter the code on GitHub, approve access, and return to the app.
   The app detects success automatically and shows **Connected** with your
   GitHub username.
4. Type a task (one bug or feature at a time).
5. Tap **Screenshot** to attach up to 3 images — they are uploaded to the private
   console repo, never made public.
6. Tap **Send to OpenCode**.
7. Watch **Activity** in the app: **Working on it…** → **Done** with a PR link.
8. Tap **Merge PR**, then install the new Sonora APK when it appears.

Your GitHub credential is stored only on your phone, in Android
Keystore-backed secure storage (`flutter_secure_storage`). It is never shown
in the UI and never logged. **Disconnect GitHub** deletes it from the phone;
to also revoke it on GitHub's side, remove the app under your GitHub
Settings → Applications.

> Upgrading from the manual-token build? Your saved token is migrated
> automatically into secure storage and removed from plain preferences.
> A manual token field remains under **Advanced settings** as a fallback;
> normal users do not need it.

## Connect GitHub setup (app owner, one-time)

“Connect GitHub” uses the GitHub Device Flow. GitHub requires this app to
have its **own** GitHub App registration (or OAuth App) — there is no shared
client ID we can borrow. The client ID is a public identifier (safe to bake
into an APK); the app never needs a client secret.

### Fastest: pre-filled GitHub App link (about 1 minute)

While signed in as the account that owns the app (e.g. `ddertmo`), open:

`https://github.com/settings/apps/new?name=OC-Console&description=Sign%20in%20for%20OC%20Console&url=https://github.com/ddertmo/oc-console-android&callback_urls[]=https://github.com/login/device&public=false&webhook_active=false&issues=write&contents=write`

Name, homepage, callback, and the Issues+Contents permissions are already
filled in. Then:

1. Check **Enable Device Flow** ✅
2. Click **Create GitHub App**
3. Copy the **Client ID**, set it as the `GITHUB_DEVICE_CLIENT_ID` variable
   (step 8 below), and rebuild (step 9 below). That's all — no client
   secret, no callback server, nothing else to configure.

### Manual alternative: GitHub App (least privilege)

1. While signed in as the account that owns the app (e.g. `ddertmo`), go to
   https://github.com/settings/apps/new
2. Fill in:
   - **GitHub App name:** `OC Console` (must be unique under your account —
     add a suffix if taken, e.g. `OC Console ddertmo`)
   - **Homepage URL:** `https://github.com/ddertmo/oc-console-android`
   - **Callback URL:** if the form requires one, enter
     `https://github.com/login/device` (ignored for device flow)
   - **Webhook:** uncheck **Active** (this app has no server/webhook)
3. Under **Identifying and authorizing users**:
   - Check **Enable Device Flow** ✅
   - Leave **Expire user-to-server tokens** checked ✅ (so you get a refresh
     token and stay connected; the app requests the `offline_access` scope)
4. Under **Repository permissions**, set only:
   - **Issues: Read and write** (post/read task comments + bot replies)
   - **Contents: Read and write** (upload screenshots to the console repo)
   - Metadata stays **Read-only** (automatically required). No other permissions.
5. Click **Create GitHub App**.
6. Open the app's settings → **Identifying and authorizing users** and confirm
   **Enable Device Flow** is checked. Optionally enable **User-to-server token
   expiration** under **Optional features** if prompted.
7. Copy the **Client ID** (looks like `Iv1...` / `Iv23...`). This is public —
   it is not a secret.
8. In this repo: **Settings → Secrets and variables → Actions → Variables →
   New repository variable**:
   - `GITHUB_DEVICE_CLIENT_ID` = the Client ID from step 7
   - Optional: `GITHUB_DEVICE_REPOSITORY_ID` = `1492942458`
     (restricts the issued token to `ddertmo/opencode-console` only)
   - Leave `GITHUB_AUTH_SCOPE` unset (defaults to `offline_access`, correct
     for GitHub Apps)
9. Rebuild: **Actions → Build APK → Run workflow** (or push any commit).
   The workflow passes the client ID with `--dart-define`, so the new APK's
   **Connect GitHub** button works.
10. Install the new APK and test: Connection → **Connect GitHub** → copy the
    code → **Open GitHub to authorize** → approve → return to the app.
    When GitHub asks which repositories the app may access, select only
    `ddertmo/opencode-console`.

If the button says sign-in is “not set up yet”, the
`GITHUB_DEVICE_CLIENT_ID` variable is missing/empty or the APK was built
before it was set — set it (step 8) and rebuild (step 9).

### Alternative: OAuth App

Developer settings → **OAuth Apps** → New OAuth App → enable **Device Flow**
in its settings → use its Client ID as `GITHUB_DEVICE_CLIENT_ID` and also set
`GITHUB_AUTH_SCOPE=repo`. OAuth tokens are broader (`repo` scope) and do not
refresh like GitHub App tokens, so the GitHub App above is preferred.

### Permissions the app requests

| Permission | Why |
|---|---|
| Issues: Read and write | Post `/oc` tasks and read bot replies on the console issue |
| Contents: Read and write | Upload screenshots into the private console repo |
| (GitHub App) Metadata: Read-only | Automatically required by GitHub |

## How it works

The app is a thin GitHub client. It:

- Runs the GitHub Device Flow (`POST /login/device/code`, then polls
  `POST /login/oauth/access_token`, handling `authorization_pending`,
  `slow_down`, `access_denied`, and `expired_token`) and refreshes expiring
  tokens automatically.
- POSTs a `/oc ...` comment to the console issue (REST API).
- Uploads screenshots as files in the private console repo and puts their raw
  URLs in the comment (the OpenCode workflow downloads them with its own token).
- Polls the issue comments every 20 seconds and renders the latest bot replies.

GitHub Actions does the planning, research, coding, PR, and APK build.

Tokens never appear in the UI or logs. Disconnecting deletes the local token;
revoking on GitHub's side is done in GitHub Settings → Applications.

## Testing

CI runs `flutter test` (mock-HTTP unit tests for device-code parsing,
pending→success polling, denial handling, and token refresh) before building.

Manual checks on a phone (after the one-time GitHub App setup above):

- First-time connect, successful authorization → “Connected as @you”
- Cancel in the app during authorization → back to “Not connected”
- Deny access on GitHub → error state with **Try again**
- Let the code expire (15 min) or kill the network mid-poll → clear error, retry works
- Restart the app while connected → still connected
- Disconnect → reconnect → works again
- Send a task with a screenshot after connecting → bot replies appear in Activity

## Build from source

Set the client ID (see setup above), then:

```bash
flutter pub get
flutter build apk --release \
  --dart-define=GITHUB_CLIENT_ID=<your-client-id>
```

Pushing to `main` also builds via `.github/workflows/build-apk.yml`, passing
the `GITHUB_DEVICE_CLIENT_ID` repository variable, and updates the
`apk-latest` release.

## Credits

- GitHub logo: GitHub, Inc. — used to identify the GitHub service this app talks
  to. Mark rendered from [Simple Icons](https://simpleicons.org) (CC0).
- Device flow follows GitHub's official docs:
  https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-user-access-token-for-a-github-app
- Built with Flutter, `flutter_secure_storage`, and the public GitHub REST API.

## License

The app source in this repository is provided as-is for personal use.
