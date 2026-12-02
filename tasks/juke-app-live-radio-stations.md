---
id: juke-app-live-radio-stations
title: Live internet radio stations (WERS, KEXP, your own) on the Juke iPhone dial
status: in_progress
priority: p2
owner: claude
area: clients
label: CLIENTS
complexity: 3
updated_at: 2026-11-30
---

## Goal

Favourite real radio stations play their live streams inside the Juke iPhone app, from the same FM dial as Juke
stations, with the current song matched to Spotify so it can be reacted to, saved and turned into a station.

## Scope

- iOS only (`mobile/ios/jukeapp`): an AVPlayer-based live player with background audio, lock-screen and Control
  Center info and play/stop commands.
- Built-in WERS 88.9 and KEXP 90.3, plus user-added stations (name, frequency, stream URL) stored on the device.
- A LIVE lane on the FM dial; tuning a live station pauses Spotify radio and starts the stream, tuning a Juke
  station stops the stream.
- Now playing from the stream's ICY `StreamTitle`, matched to a Spotify track through `GET radio/crate/?kind=tracks&q=`;
  reactions (`PUT radio/reactions/` with no station), Save this moment (Memories) and Start radio from this song.

## Out Of Scope

- macOS and Android clients; any change to `mobile/shared/JukeRadio` or the backend.
- Logging DJ-picked songs as listening events or taste signals.
- Syncing user-added stations between devices.

## Acceptance Criteria

- WERS and KEXP appear on the dial and play; the stream continues with the phone locked.
- The lock screen shows the station and song; play/stop work from it.
- A station added with a stream URL plays and can be removed.
- Tuning a Juke station stops the stream; starting a live station pauses Spotify radio.
- A matched song shows artwork; reactions and saves reach the backend with no station.

## Execution Notes

- Mode: `ASYNC` (decisions taken with the user on 2026-11-30; see `docs/juke-app-ios/next-build.md`).
- Worktree `~/Documents/juke-external-radio`, branch `juke-app/external-radio-stations`.
- Key files: `JukeApp/Services/LiveRadio*.swift`, `JukeApp/Views/Radio/FMDialView.swift`,
  `JukeApp/Views/Radio/LiveNowPlayingCard.swift`, `JukeApp/App/VibeAppModel.swift`, `JukeApp/Info.plist`.
- Streams: WERS `playerservices.streamtheworld.com/api/livestream-redirect/WERSFMAAC.aac`,
  KEXP `kexp.streamguys1.com/kexp160.aac`; both carry `StreamTitle='Artist - Title'`.
- Risks: station stream URLs can change; App Store review of background audio (TestFlight internal only for now);
  station terms if Juke is ever distributed beyond personal use.

## Handoff

- Completed: live player, LIVE dial lane, live Now Playing card, add/remove stations (Settings), Spotify matching,
  reactions/save/start-radio, lock screen; unit tests (`LiveRadioPlayerTests.swift`) and a tuner UI test; real WERS and
  KEXP streams verified in the simulator (play + song titles). Built as 0.2.0 (202611300001), rebuilt as 202611300002 with the PR review fixes.
- Next: test on a phone (background, lock screen, Bluetooth/CarPlay); consider `.pls`/`.m3u` playlist links in the add form.
- Blockers: none. Note: `MemoryNextUITests.testNextStepsToTheNextMemoryChronologically` already fails on master.
