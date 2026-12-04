# Juke App for iPhone — release status

## 0.2.0 (202612040003) · Live radio for the existing Juke iOS app · December 4, 2026

- Uses the exact TestFlight bundle ID, `com.juke.ios`, and carries forward the previous upload's export-compliance setting.
- Reuses the opaque app icon from the previous successful TestFlight upload after Apple rejected the icon with an alpha channel.
- The preceding archive used the same app code. All 231 unit tests passed on rerun and all 5 radio tuner UI tests passed.
- Archive: `~/Documents/juke-builds/JukeApp-0.2.0-202612040003.xcarchive`.
- Upload: accepted by App Store Connect for internal TestFlight on December 4, 2026. Xcode reported `EXPORT SUCCEEDED` and Apple began processing.

## 0.2.0 (202612040002) · Live radio for the existing Juke iOS app · December 4, 2026

- Rebuilt the live-radio release using the existing TestFlight app's exact bundle ID, `com.juke.ios`.
- Carried forward the export-compliance setting from the previously uploaded Juke iOS build.
- Checks: 231 unit tests passed on rerun after a timing-sensitive live-radio test failed on the first run. All 5 radio tuner UI tests passed.
- Archive: `~/Documents/juke-builds/JukeApp-0.2.0-202612040002.xcarchive`.
- Upload failed validation because the app icon had an alpha channel. Superseded by 202612040003.

## 0.2.0 (202612040001) · Live radio, as com.juke.iOS · December 4, 2026

- Same app as 202611300002 (live radio, merged in #267), with the bundle ID changed from `com.juke.app` to
  `com.juke.iOS`, the bundle ID of Juke's App Store Connect app. Test bundles, the sign-in URL type's name, the
  identifier registry, `scripts/build_and_run_ios.sh` and docs follow it. Unchanged: the `juke-app://` scheme, the
  keychain item name and the shared keychain group `com.juke.vibe.shared`.
- 202611300002 was never uploaded and is superseded.
- Checks: 231 unit tests pass; UI tests 53/54, including the live-radio dial test (the failing
  `MemoryNextUITests.testNextStepsToTheNextMemoryChronologically` also fails on master).
- Archive: `~/Documents/juke-builds/JukeApp-0.2.0-202612040001.xcarchive` (ARCHIVE SUCCEEDED; `com.juke.iOS`,
  0.2.0, 202612040001, audio background mode, live-radio code and the WERS/KEXP streams inside).
- Upload failed. App Store Connect could not find the case-sensitive bundle ID `com.juke.iOS`. Superseded by 202612040002.
- Branch `juke-app/bundle-id-ios`.

## 0.2.0 (202611300002) · Live radio: WERS and KEXP on the dial · November 30, 2026

- Live internet radio inside Juke: WERS 88.9 and KEXP 90.3 built in, plus stations you add (name, frequency, stream
  link, kept on the phone). They sit on a LIVE lane of the FM dial; tuning one pauses Juke radio and starts the stream.
- Background audio, lock screen and Control Center (station, song, artwork; play/stop only).
- The song on air comes from the stream (`StreamTitle`) and is matched on Spotify through `radio/crate` search, which
  enables artwork, artist/album details, reactions (no station), Save this moment and Start radio from this song.
- No backend changes. Branch `juke-app/external-radio-stations`.
- PR review fixes (Copilot) in build 202611300002: lock-screen commands hop to the main actor instead of asserting it;
  a Memories song or a failed Spotify pause no longer leaves the stream playing alongside; sign-out clears live
  reactions (and drops ones still being sent); a failed Spotify lookup is retried instead of cached as "not on
  Spotify"; metadata and end/fail notifications from a replaced stream or another AVPlayer are ignored; matching
  needs the same first-credited artist and keeps title text such as "(Parts I-V)". Also untracked a committed
  `.derived-data-release/` build cache and added it to `.gitignore`.
- Archive: `~/Documents/juke-builds/JukeApp-0.2.0-202611300002.xcarchive`. Build 202611300001 was archived but
  never uploaded and is superseded.
- Checks: 231 unit tests pass; `RadioTunerUITests` 5/5. Full UI run for 202611300001: 53/54 (the failing
  `MemoryNextUITests` also fails on master).
- Upload: not done yet. The first try stopped at "Failed to Use Accounts" (Xcode sign-in expired; now fixed). The
  next stopped at "App record with bundle identifier com.juke.app not found on App Store Connect": the app needs a
  record in App Store Connect (Apps → + → New App, bundle ID `com.juke.app`) before any build can be uploaded.
- PR: https://github.com/embario/juke/pull/267
