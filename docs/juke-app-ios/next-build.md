# Notes for 0.2.0 (202611300001) (from testing 0.1.0 (202610110003), November 30, 2026) — all done in build 202611300001

- [x] **Live radio on the dial** WERS 88.9 (Boston) and KEXP 90.3 (Seattle) sit on the FM dial at their real
      frequencies, marked LIVE, and play their live internet streams inside Juke.
      Decision: on the dial; tuning a live station switches right away (Spotify radio pauses, the stream starts).
      Tuning a Juke station stops the stream and starts that station on Spotify.
- [x] **Plays like a radio** The stream keeps playing in the background and with the phone locked; the lock screen and
      Control Center show the station and song with play/stop (no skip or previous on a live stream).
- [x] **Add your own live stations** Any station with a stream URL can be added with a name and frequency, saved on
      the phone, and removed again. WERS and KEXP are built in.
      Decision: "built in + add your own".
- [x] **What's playing, matched to Spotify** The song and artist come from the stream itself; Juke looks each song up
      on Spotify so it shows artwork and you can react with emoji, save the moment to Memories, or start a Juke station
      from it.
      Decision: "song + match to Spotify".
      Assumption: songs a DJ plays are not logged as your listening (they don't feed your taste profile on their own);
      only your reactions and saves are sent.
- [x] **Version** 0.1.0 → 0.2.0, build 202611300001; rebuilt as 202611300002 with the PR review fixes.
      Decision: 0.2.0 on branch juke-app/external-radio-stations with a PR.
