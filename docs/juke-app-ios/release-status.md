# Juke App for iPhone — release status

## 0.2.0 (202611300001) · Live radio: WERS and KEXP on the dial · November 30, 2026

- Live internet radio inside Juke: WERS 88.9 and KEXP 90.3 built in, plus stations you add (name, frequency, stream
  link, kept on the phone). They sit on a LIVE lane of the FM dial; tuning one pauses Juke radio and starts the stream.
- Background audio, lock screen and Control Center (station, song, artwork; play/stop only).
- The song on air comes from the stream (`StreamTitle`) and is matched on Spotify through `radio/crate` search, which
  enables artwork, artist/album details, reactions (no station), Save this moment and Start radio from this song.
- No backend changes. Branch `juke-app/external-radio-stations`.
- Archive: `~/Documents/juke-builds/JukeApp-0.2.0-202611300001.xcarchive` (ARCHIVE SUCCEEDED).
- Checks: 227 unit tests pass; UI tests 53/54 (the failing `MemoryNextUITests` also fails on master).
- Upload: not done yet. `xcodebuild -exportArchive` stopped with "Failed to Use Accounts" (Xcode's saved Apple Account sign-in has expired). Re-sign in under Xcode → Settings → Accounts and rerun the export.
- PR: https://github.com/embario/juke/pull/267
