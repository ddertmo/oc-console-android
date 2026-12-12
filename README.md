# OC Console

A small Android app for sending OpenCode tasks from your phone to the private
`ddertmo/opencode-console` GitHub issue — with screenshots — and watching the
result (Working → PR → APK).

Sign-in is one tap: **Continue with GitHub** → GitHub login/authorize in the
browser → automatically back in the app, Connected. No codes to copy, no
token to paste.

## Download

**APK (always latest build):**
https://github.com/ddertmo/oc-console-android/releases/download/apk-latest/OC-Console.apk

Release page:
https://github.com/ddertmo/oc-console-android/releases/tag/apk-latest

Sideload it (debug-signed release build). Android may ask you to allow installs
from your browser/files app.

## Use

1. Open **OC Console** → **Connection** → tap **Continue with GitHub**.
2. GitHub opens in the browser/Custom Tab. Sign in if asked, then tap
   **Authorize** for OC Console.
3. You return to the app automatically, already **Connected** as your
   GitHub username, with the repository shown.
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

> Upgrading? Previously saved tokens (manual or device-flow) are migrated
> into secure storage and keep working where possible. A manual token field
> remains under **Advanced settings** as a fallback; normal users do not
> need it.

## Connect GitHub setup (app owner, one-time)

Browser sign-in needs three owner-side pieces. Ordinary users only ever tap
**Continue with GitHub**.

### A. GitHub App

1. While signed in as the account that owns the app (e.g. `ddertmo`), go to
   https://github.com/settings/apps/new
2. Fill in:
   - **GitHub App name:** `OC Console` (must be unique under your account —
     add a suffix if taken, e.g. `OC Console ddertmo`)
   - **Homepage URL:** `https://github.com/ddertmo/oc-console-android`
   - **Callback URL:** exactly `occonsole://auth`
   - **Webhook:** uncheck **Active** (this app has no webhook server)
3. Under **Identifying and authorizing users**:
   - Leave **Enable Device Flow** **unchecked** — it is no longer used
   - Leave **Expire user-to-server tokens** checked ✅ (the app requests the
     `offline_access` scope, so it receives a refresh token and stays signed in)
4. Under **Repository permissions**, set only:
   - **Issues: Read and write** (post/read task comments + bot replies)
   - **Contents: Read and write** (upload screenshots to the console repo)
   - Metadata stays **Read-only** (automatically required). No other permissions.
5. Click **Create GitHub App**.
6. In the app settings, copy the **Client ID** (public, looks like `Iv1...`),
   then **Generate a new client secret** and copy it once. The secret goes
   only into the auth proxy (step B) — never into this repo or the APK.

### B. Auth proxy (free Cloudflare Worker)

GitHub requires the client secret to exchange an authorization code, and a
secret must never ship inside an app. The tiny stateless proxy in
[`auth-proxy/`](auth-proxy/) holds it server-side. It stores and logs nothing.

Easiest setup (dashboard, no local tools — free tier is plenty):

1. Create a free Cloudflare account; note your `*.workers.dev` subdomain.
2. **Workers & Pages → Create → Worker**, name it `oc-console-auth`, deploy
   the starter, then **Edit code**: replace everything with the contents of
   [`auth-proxy/worker.js`](auth-proxy/worker.js) and **Deploy**.
3. Worker **Settings → Variables and Secrets**, add:
   - `CLIENT_ID` (plain text) = Client ID from step A6
   - `CLIENT_SECRET` (**Secret** type) = client secret from step A6
   - `REDIRECT_URI` (plain text) = `occonsole://auth`
   - `REPOSITORY_ID` (plain text, optional) = `1492942458`
     (pins issued tokens to `ddertmo/opencode-console`; the repo in
     `wrangler.toml` already sets `REDIRECT_URI`)
4. Copy the worker URL, e.g. `https://oc-console-auth.<you>.workers.dev`.
   Opening `<url>/health` should show `{"ok":true,...}`.

Command-line alternative: `cd auth-proxy && npx wrangler login &&
npx wrangler secret put CLIENT_SECRET && npx wrangler deploy`
(plus `CLIENT_ID`/`REPOSITORY_ID` via `wrangler secret put` or dashboard).

### C. Repository variables + rebuild

In this repo: **Settings → Secrets and variables → Actions → Variables →
New repository variable**:

| Variable | Value |
|---|---|
| `GITHUB_CLIENT_ID` | Client ID from A6 (public) |
| `GITHUB_AUTH_PROXY_URL` | Worker URL from B4 (public) |
| `GITHUB_AUTH_REPOSITORY_ID` | `1492942458` (optional) |
| `GITHUB_AUTH_SCOPE` | leave unset (defaults to `offline_access`) |

Then rebuild: **Actions → Build APK → Run workflow** (or push any commit).
The workflow passes these public values with `--dart-define`.

If **Continue with GitHub** says sign-in “isn’t available yet”, one of the
variables is missing/empty or the APK predates them — set them and rebuild.

When GitHub asks which repositories the app may access during first
authorization, select only `ddertmo/opencode-console`.

### Security notes

- The client secret exists **only** in Cloudflare (secret env var). It is
  never in this repo, the APK, or the app.
- The proxy is stateless: codes/verifiers/tokens are forwarded to GitHub
  and immediately returned to the app, never stored or logged.
- The proxy URL itself is public; using it still requires a genuine code +
  PKCE verifier from a GitHub authorization for this app, and resulting
  tokens act only as the authorizing user, limited to the app's
  permissions (and pinned repository when configured).
- If the secret ever leaks: generate a new one in the GitHub App settings
  and update the Cloudflare secret.

### Alternative: OAuth App

Developer settings → **OAuth Apps** → New OAuth App with callback
`occonsole://auth` → use its Client ID + a generated secret in the proxy
(step B), and set `GITHUB_AUTH_SCOPE=repo`. OAuth tokens are broader
(`repo` scope), so the GitHub App above is preferred.

## How it works

The app is a thin GitHub client. It:

- Signs in with the browser authorization-code flow + PKCE
  (`flutter_appauth` / AppAuth in a Custom Tab, random `state`, S256):
  GitHub → redirect to `occonsole://auth` → the app exchanges the code
  through the auth proxy and stores the tokens in secure storage.
  Expiring tokens are refreshed automatically (via the proxy).
- POSTs a `/oc ...` comment to the console issue (REST API).
- Uploads screenshots as files in the private console repo and puts their raw
  URLs in the comment (the OpenCode workflow downloads them with its own token).
- Polls the issue comments every 20 seconds and renders the latest bot replies.

GitHub Actions does the planning, research, coding, PR, and APK build.

Tokens never appear in the UI or logs. Disconnecting deletes the local token;
revoking on GitHub's side is done in GitHub Settings → Applications.

## Testing

CI runs three suites before building the APK:

- `flutter analyze` (non-blocking)
- `node --test auth-proxy/worker.test.mjs` — proxy exchange/refresh,
  redirect validation, repository pinning, fail-closed config
- `flutter test` — proxy client, token parsing, error mapping

Manual checks on a phone (after the one-time setup above):

- First-time sign-in: tap → GitHub → Authorize → back in app, Connected
- Browser already logged in → straight to the authorize screen
- Deny on GitHub, or close/back out of the browser → cancelled, still usable
- Airplane mode during sign-in → clear error, retry works
- Restart the app while connected → still connected
- Disconnect → reconnect → works again
- Send a task with a screenshot after connecting → bot replies appear in Activity

## Build from source

```bash
flutter pub get
flutter build apk --release \
  --dart-define=GITHUB_CLIENT_ID=<your-client-id> \
  --dart-define=GITHUB_AUTH_PROXY_URL=<your-worker-url>
```

Pushing to `main` also builds via `.github/workflows/build-apk.yml`, passing
the repository variables above, and updates the `apk-latest` release.

## Credits

- GitHub logo: GitHub, Inc. — used to identify the GitHub service this app talks
  to. Mark rendered from [Simple Icons](https://simpleicons.org) (CC0).
- Browser sign-in follows GitHub's official web-flow docs:
  https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-user-access-token-for-a-github-app
  and the [AppAuth](https://appauth.io) / `flutter_appauth` libraries.
- Built with Flutter, `flutter_appauth`, `flutter_secure_storage`, and the
  public GitHub REST API.

## License

The app source in this repository is provided as-is for personal use.
