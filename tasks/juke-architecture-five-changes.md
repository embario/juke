---
id: juke-architecture-five-changes
title: Juke architecture roadmap - platform first, providers at the edges, data plane, event stream, outcome metrics
status: in_progress
priority: p1
owner: claude
area: platform
label: ALL/GENERAL
complexity: 5
updated_at: 2026-11-30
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
| Measure play-weighted coverage (`export_identity_coverage_metrics` on Neptune, 1% sample) | 5 | this file, Handoff | done (2026-11-30 baseline) |
| Serve-time Spotify ID lookup and passive ID collection in radio | 2 | `tasks/radio-serve-time-provider-resolution.md` | done (PR #265) |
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
- Code slices branch from `master` (`juke-app/<slice>`) and PR into it (`integration/juke-app` was merged and deleted in #177).
- Do not do new work in the fleet's shared `implementor` worktree; use a separate worktree.
- Risks: every serve-time lookup spends the same Spotify developer quota as sign-in, so lookups are
  capped per request, negative results are cached, and the circuit breaker applies.

## Handoff

- Completed: architecture doc written and updated with the owner's decisions; this roadmap; the
  serve-time lookup slice implemented and tested locally (see its task file).
- Play-weighted coverage baseline (Neptune, 2026-11-30, before the serve-time slice was deployed):
  `export_identity_coverage_metrics --sample-percent 1 --staging-tablespace juke_mlcore_hot`, run in
  `juke-dev-backend-1` with `PGOPTIONS='-c temp_file_limit=60GB -c temp_tablespaces=juke_mlcore_hot'` so temp
  data stayed off the 70 GB root disk (Postgres's default temp location). 73 minutes; disk unchanged on `/` and ZFS.
  Sample: 16,615,603 plays over 6,930,166 final-target items; no unresolved redirect chains.

  | Identifier | Plays covered | Items covered |
  | --- | --- | --- |
  | MBID | 43.4% | 27.1% |
  | ISRC alias | 30.2% | 13.9% |
  | Spotify alias | 3.2% | 1.2% |

  Reading: only 3.2% of plays land on an item radio can play without a lookup. 30.2% have an ISRC, so
  serve-time lookup can reach up to ~10x more of what people play. The ~70% of plays with no ISRC need the
  artist/title/duration fallback, and the 56.6% with no MBID need it most. Metrics are in
  `/srv/monitoring/node-exporter/textfile/mlcore_identity_coverage.prom`.
- Neptune metrics read on 2026-11-29 (file reads):
  - Identity (June export): 10.9M MBID recordings, 120.1M MSID items, 5.88M unique MusicBrainz ISRCs,
    15.5M active MSID→MBID redirects.
  - Spotify hydration: 316,329 matched, 142,759 ambiguous, 109,190 no_match, 5,211 dead,
    6,413,153 pending ISRCs. At the hydrator's pace the backlog would take years; serve-time lookup
    only spends quota on what radio actually plays.
- Next: deploy the serve-time slice to the dev stack on Neptune and re-run the 1% export after a few weeks of
  listening to measure the Spotify share; freeze Android/CLI feature rows in the index; write the artist/title
  fallback task (biggest remaining gap).
- Blockers: none.
