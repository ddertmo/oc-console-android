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

1. Type a task (one bug or feature at a time).
2. Tap **Screenshot** to attach up to 3 images — they are uploaded to the private
   console repo, never made public.
3. Tap **Send to OpenCode**.
4. Watch **Activity** in the app: **Working on it…** → **Done** with a PR link.
5. Tap **Merge PR**, then install the new Sonora APK when it appears.

**Advanced settings** (collapsed by default) only holds the target
`owner` / `repo` / `issue` defaults: `ddertmo` / `opencode-console` / `1`.
Normal users never need to touch it.

## How it works

The app is a thin GitHub client. It:

- Validates your token with `GET /user` and stores it in Android
  Keystore-backed secure storage (`flutter_secure_storage`). It is never
  shown in the UI and never logged.
- POSTs a `/oc ...` comment to the console issue (REST API).
- Uploads screenshots as files in the private console repo and puts their raw
  URLs in the comment (the OpenCode workflow downloads them with its own token).
- Polls the issue comments every 20 seconds and renders the latest bot replies.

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
