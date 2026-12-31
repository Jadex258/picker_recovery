# Contributing to picker_recovery

## Quickest path: small documentation fix

For a typo or small docs correction, you can use GitHub's web editor (no Flutter install needed):

1. Open the file on GitHub and choose **Edit** (forking if prompted).
2. Make the prose change, use **Preview** to check formatting, and confirm any links you touched still point to the right place.
3. Open a pull request to `main` in `Jadex258/picker_recovery` and describe what changed.

CI runs on pull requests. In the PR, say which checks you ran (or "docs-only, no local checks").
No issue is required for a small docs fix. If an existing issue or pull request already covers it, comment there instead of duplicating work.

## Before you start

- Search existing issues and pull requests: https://github.com/Jadex258/picker_recovery/issues and https://github.com/Jadex258/picker_recovery/pulls
- For a bug, include a minimal reproduction, observed behavior, expected behavior, and environment details (package version, Flutter/Dart, Android version/device or emulator, picker source, and whether the app was restarted).
- For larger behavior or API changes, open a GitHub issue first so the problem and scope are clear before code work starts. (GitHub Discussions is not enabled for this repository.)

## Local setup for code or larger doc changes

Supported minimums (from `pubspec.yaml`): Dart `^3.13.0`, Flutter `>=3.47.0`.
CI currently runs Flutter `3.47.5` (Dart `3.13.4`) on `ubuntu-latest` (`.github/workflows/ci.yml`). Versions inside the declared range other than the verified minimum and CI version are not routinely tested.

1. Fork `https://github.com/Jadex258/picker_recovery` on GitHub.
2. Clone your fork and create a branch (replace `<your-github-user>` with your GitHub username):

```sh
git clone https://github.com/<your-github-user>/picker_recovery.git
cd picker_recovery
git remote add upstream https://github.com/Jadex258/picker_recovery.git
git checkout -b docs/clarify-recovery
```

3. Make your change, then stage and review the specific file(s) you changed:

```sh
git add CONTRIBUTING.md
git diff --staged
```

4. Commit and push the branch to your fork:

```sh
git commit -m "docs: clarify recovery checklist"
git push -u origin docs/clarify-recovery
```

5. Open a pull request from `docs/clarify-recovery` in your fork to `main` in `Jadex258/picker_recovery`. In the PR, say which checks you ran.

## Checks

CI runs on pull requests. Run the checks that match your change locally when you can, and report what you ran or skipped.

Mandatory root checks for code changes (from the repository root; same commands CI runs):

```sh
flutter pub get
dart format --output=none --set-exit-if-changed .
flutter analyze --fatal-infos
flutter test
```

Mandatory example checks when example-related code changes (from `example/`):

```sh
cd example
flutter pub get
flutter analyze --fatal-infos
flutter test
```

Useful optional checks (not required for every docs change):

- Coverage (root): `flutter test --coverage`
- Example debug APK (Android/tooling change): `cd example` then `flutter build apk --debug`
- Android process-death manual walkthrough (recovery behavior change): see `example/README.md` "Try a process death" and the root `README.md` "Android process-death walkthrough". This needs an Android emulator/device; it is not required for documentation-only changes.

Focused test example (root):

```sh
flutter test test/recovery_coordinator_test.dart
```

Use a focused test while iterating, then run the full relevant test suites before opening a pull request.

## Relevant directories

- `lib/` - package source (`lib/src/` for implementation, `lib/picker_recovery.dart` public API).
- `test/` - package tests; `test/support/` contains test helpers.
- `example/` - runnable Android example app.
- `example/lib/` and `example/test/` - example source and tests.
- `.github/workflows/` - CI configuration.

## Recovery-change checklist

For changes that touch recovery, persistence, or media lifecycle, confirm the change preserves these invariants:

- Android single-image scope only; no multi-pick or non-Android recovery promise.
- Recovery is explicit (no automatic startup recovery/timers) and there is one app-wide picker owner.
- A recovered result is a candidate, not proof of association; host confirmation happens before accept.
- Durable save happens before accept; accept/discard persist the decision before package deletion.
- Retained copies remain protected across restart and journal repair/replay when media and ownership storage are intact.
- Refusal to delete is distinct from retryable I/O failure; neither outcome deletes bytes.
- Legacy (0.1.0) retention rules remain intact; no guaranteed delivery and no automatic purge.
- Process death is distinct from activity recreation; tests/notes must not conflate them.

Include regression proof appropriate to the change (focused unit/widget test, or a manual Android note when the behavior depends on process death). Use synthetic fixtures only; never include real private images, production journals, secrets, or personal identifiers.

## Opening a pull request

- Keep the PR focused and describe the problem, the change, and how you verified it.
- Link the related issue when one exists.
- Open the PR against `main` with the verification you actually ran (or clearly note what was skipped/not applicable).
- Maintainers review for correctness, scope, compatibility with the recovery guarantees above, and test evidence. Review feedback or a request for changes does not mean the contribution is unwelcome; approval is not promised.

## Reporting issues and security

- Use the issue forms for bugs, feature requests, and documentation improvements.
- Do not put secrets, raw journals, personal media, or sensitive logs in public issues.
- For vulnerabilities, follow `SECURITY.md` and use the private reporting route described there. Do not report vulnerabilities in public issues.
