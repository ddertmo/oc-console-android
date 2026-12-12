# OC Console

A small Android app for sending OpenCode tasks from your phone to the private
`ddertmo/opencode-console` GitHub issue — with screenshots — and watching the
result (Working → PR → APK).

## Download

**APK (always latest build):**
https://github.com/ddertmo/oc-console-android/releases/download/apk-latest/OC-Console.apk

Release page:
https://github.com/ddertmo/oc-console-android/releases/tag/apk-latest

Sideload it (debug-signed release build). Android may ask you to allow installs
from your browser/files app.

## Setup (once)

1. Create a GitHub token that can access `ddertmo/opencode-console`:
   - Fine-grained token: **Issues: Read and write** + **Contents: Read and write**
   - Classic token: `repo` scope
2. Open OC Console → **Connection** → paste the token → **Save**.

The token is stored only in the app's private storage on your phone.

## Use

1. Type a task (one bug or feature at a time).
2. Tap **Screenshot** to attach up to 3 images — they are uploaded to the private
   console repo, never made public.
3. Tap **Send to OpenCode**.
4. The app shows the bot's replies: **Working on it…** → **Done** with a PR link.
5. Tap **Merge PR**, then install the new Sonora APK when it appears.

## How it works

The app is a thin GitHub client. It:

- POSTs a `/oc ...` comment to the console issue (REST API).
- Uploads screenshots as files in the private console repo and puts their raw
  URLs in the comment (the OpenCode workflow downloads them with its own token).
- Polls the issue comments every 20 seconds and renders the latest bot replies.

GitHub Actions does the planning, research, coding, PR, and APK build.

## Build from source

Push to `main`; `.github/workflows/build-apk.yml` builds the APK on GitHub
Actions and updates the `apk-latest` release. Local build:

```bash
flutter pub get
flutter build apk --release
```

## Credits

- GitHub logo: GitHub, Inc. — used to identify the GitHub service this app talks
  to. Mark rendered from [Simple Icons](https://simpleicons.org) (CC0).
- Built with Flutter and the public GitHub REST API.

## License

The app source in this repository is provided as-is for personal use.
