# OC Console efficiency plan (single user)

Do one item per task. Do not add features.

1. `.github/workflows/build-apk.yml`: add `paths-ignore: ['**.md']` to the push trigger.
2. Poll only while the app is in the foreground and a task is running.
3. Reuse GitHub `ETag`s (`If-None-Match`) and handle 304 responses.
4. Remove repo/workflow/release pickers if the values never change.
5. Split `lib/main.dart` into screens, a GitHub service and models, without changing behavior.

After each item, use the reviewer subagent on the diff.
