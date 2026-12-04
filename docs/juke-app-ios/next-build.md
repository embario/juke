# Notes for 0.2.1 (202612040004) (from testing 0.2.0 (202612040003), December 4, 2026)

- [x] **One tuner for every station** Live stations (WERS, KEXP, your own) are hard to find next to the stations you
      made: they're small grey pills on a strip above the dial. Put them all in one tuner.
      Decision: one row of same-size cards in frequency order; live cards carry a red LIVE dot. Where cards would
      overlap (WERS 88.9 next to My Station 88.7), the live card slides to the nearest open spot but keeps its real
      frequency label. The extra strip goes, so the tuner gets shorter. "+ New" offers a Juke station or a live station.
      Change while building: "nearest open spot" pushed WERS to 94.5 and KEXP to 99.3 on a dial with stations at 88.7
      and 92.3 (out of order, off screen). Instead every card keeps frequency order and a crowd spreads out evenly
      around the frequencies it wants: My Station, WERS, KEXP, Sunday Slow now sit side by side from 88.1. The tick
      numbers are gone (cards carry their own frequency), a drag that rests before letting go no longer flings past
      the card, and the tuner stays open when you dial from a Juke station onto a live one.
- [x] **Turn off the Face ID lock** Let the lock (Face ID or passcode) be switched off.
      Assumption: Settings → Privacy lock gets a "Lock with Face ID" switch, on by default as today. Off: Juke never
      locks, on launch or after time away, and "Lock after" / "Lock now" are hidden. iOS only; the shared lock code that
      the Mac app also uses stays as it is.
- [x] **KEXP songs found on Spotify** On KEXP the song on air ("PEOPLE" by Tunde Adebimpe) said "Not on Spotify",
      though Spotify has it.
      Root cause: KEXP's stream metadata names the DJ and show ("Troy Nelson - The Morning Show"), not the song, so
      Juke searched Spotify for a song called "The Morning Show".
      Decision: read KEXP's song from its public playlist feed (api.kexp.org); air breaks show as such, not as "Not on
      Spotify". Also: a failed search is no longer remembered as "not on Spotify", and a missed match is retried with
      a title-and-artist search.
- [x] **Version** 0.2.0 → 0.2.1, build 202612040004.
      Decision: 0.2.1.
