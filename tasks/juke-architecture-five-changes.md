---
id: juke-architecture-five-changes
title: Juke architecture roadmap - platform first, providers at the edges, data plane, event stream, outcome metrics
status: in_progress
priority: p1
owner: claude
area: platform
label: ALL/GENERAL
complexity: 5
updated_at: 2026-11-29
---

## Goal

Make Juke a provider-neutral music platform that the Juke app and the side games (ShotClock,
TuneTrivia, PowerHour) build on. The full write-up, with diagrams, is the doc
"Juke Architecture: Five Changes" (https://claude.ai/artifact/BxNGjx3gWBHhkovaJhYXkk).

## Decisions (owner, 2026-11-29)

- No public launch: Juke is a personal project. Android is not needed; Spotify's development-mode
  user cap is not a blocker.
- Spotify stays the default player, using the owner's own account. Apple Music's catalog API
  (developer token, no subscription) is used for lookups and discovery only.
- North-star metric: weekly radio listening minutes per active user.
- The side games stay in this repository. They are why Juke exists; platform work comes first so
  they can build on it.

## Scope (the five changes, in order)

1. **Platform first, apps downstream.** Apple and web clients keep moving; Android and the Go CLI
   get no new features; the games get fixes now and new features as platform pieces land.
2. **Providers become adapters at the edges.** Rank on `juke_id`; look up a playable provider ID
   only for served picks and cache it permanently; collect Spotify ID/ISRC pairs from responses
   Juke already receives; Juke-owned accounts with Spotify as a linked connection; an Apple Music
   catalog adapter for lookups and discovery.
3. **A separate data platform.** MusicBrainz/ListenBrainz processing, the identity graph and
   training move out of the product database and publish small versioned snapshots
   (popular-track aliases, embeddings, top-K neighbours) that the recommender serves from.
4. **One event stream plus a realtime layer.** Play/skip/complete/save/react/search/recognize/memory
   events in one append-only stream feeding in-session ranking, training and WebSocket delivery.
5. **Measure outcomes, not inputs.** North-star metric, per-pick ranker attribution, live ranker
   comparison, play-weighted identity coverage.

## Slices

| Slice | Change | Task file | Status |
| --- | --- | --- | --- |
| Measure play-weighted coverage (`export_identity_coverage_metrics` on Neptune; never run yet) | 5 | this file, Handoff | blocked (owner go-ahead) |
| Serve-time Spotify ID lookup and passive ID collection in radio | 2 | `tasks/radio-serve-time-provider-resolution.md` | review |
| Freeze Android/CLI feature work in `tasks/_index.md` | 1 | this file | ready |
| Juke-owned accounts with Spotify as a linked connection | 2 | to write | ready |
| Apple Music catalog adapter (ISRC lookups, discovery) | 2 | to write | ready |
| Artist/title/duration fallback lookup (needs MusicBrainz recording metadata on canonical items) | 2 | to write | ready |
| Data platform split and serving snapshots | 3 | to write | ready |
| Unified event stream and Channels realtime layer | 4 | to write | ready |
| North-star metric and ranker attribution | 5 | to write | ready |

## Out Of Scope

- Apple Music playback (MusicKit) until there is a reason for it.
- Moving the side games out of the repository.
- Restarting or speeding up the Spotify hydrator (shared quota with sign-in).

## Acceptance Criteria

- Each slice has its own task file before substantial implementation starts.
- Radio can play MLCore picks that had no pre-hydrated Spotify alias.
- Play-weighted coverage is reported before and after each identity slice.

## Execution Notes

- Mode: `ITERATIVE`. The owner refines scope as slices land.
- Code slices branch from `integration/juke-app` (`juke-app/<slice>`) and PR into it.
- Do not do new work in the fleet's shared `implementor` worktree; use a separate worktree.
- Risks: every serve-time lookup spends the same Spotify developer quota as sign-in, so lookups are
  capped per request, negative results are cached, and the circuit breaker applies.

## Handoff

- Completed: architecture doc written and updated with the owner's decisions; this roadmap; the
  serve-time lookup slice implemented and tested locally (see its task file).
- Neptune metrics read on 2026-11-29 (read-only file reads, no queries):
  - `mlcore_identity_coverage.prom` does not exist: `export_identity_coverage_metrics` has never run, so
    play-weighted coverage is still unknown. Running it scans a `TABLESAMPLE` of the session table and
    creates staging tables on the shared database; it needs the owner's go-ahead.
  - Identity (June export): 10.9M MBID recordings, 120.1M MSID items, 5.88M unique MusicBrainz ISRCs,
    15.5M active MSID→MBID redirects.
  - Spotify hydration: 316,329 matched, 142,759 ambiguous, 109,190 no_match, 5,211 dead,
    6,413,153 pending ISRCs. At the hydrator's pace the backlog would take years; serve-time lookup
    only spends quota on what radio actually plays.
- Next: owner go-ahead to run the coverage export (suggest `--sample-percent 1`); open the PR for the
  serve-time slice; freeze Android/CLI feature rows in the index.
- Blockers: coverage export waits on the owner.
