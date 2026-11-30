---
id: radio-serve-time-provider-resolution
title: Radio looks up Spotify IDs for MLCore picks when it serves them, and collects ID/ISRC pairs it already receives
status: done
priority: p1
owner: claude
area: backend
label: BACKEND/ML
complexity: 3
updated_at: 2026-11-30
---

## Goal

Radio stops dropping MLCore picks that have no pre-hydrated Spotify alias. When a pick has an ISRC,
radio looks up its Spotify ID at serve time (a few lookups per batch), caches the answer permanently as
a `CanonicalItemAlias`, and serves it. Every Spotify track object radio already fetches also links its
Spotify ID to the canonical item that owns its ISRC, at no extra API cost.

Part of change 2 in `tasks/juke-architecture-five-changes.md`.

## Scope

- `radio/services/resolution.py`: canonical ID → Spotify ID resolution in rank order: active Spotify
  alias, then ISRC alias → Spotify `isrc:` search (capped per call, negative results cached), then skip.
  Matches are written as `spotify`/`track` aliases (`source_version='radio-serve-v1'`).
- Passive collection: raw Spotify track objects from `get_tracks` and search link `spotify` aliases to the
  single canonical item that owns their ISRC (`source_version='radio-passive-v1'`).
- `mlcore_track_ids` uses the resolver; callers pass how many resolved picks they need so lookups stop early.
- Unit tests for both paths.

## Out Of Scope

- Artist/title/duration fallback (canonical items carry no title metadata yet).
- Minting new canonical items for Spotify tracks with no ISRC match.
- Following redirects from ISRC alias owners to final targets (the offline reconcile pass covers queued items).
- Apple Music lookups.

## Acceptance Criteria

- A ranked canonical item with an ISRC alias but no Spotify alias is served, and a Spotify alias row is written.
- At most `RADIO_SERVE_LOOKUPS` Spotify searches per `mlcore_track_ids` call; none once enough picks resolve.
- A failed lookup (no exact-ISRC result) is cached and not repeated within `RADIO_SERVE_MISS_TTL_SECONDS`.
- A Spotify ID already aliased to a different canonical item is served but not re-pointed.
- Passive collection never raises into the request path, never moves an existing Spotify alias, and ignores
  ISRCs with no canonical owner (an ISRC alias is unique, so it has at most one owner).
- Existing radio unit tests stay green.

## Execution Notes

- Key files: `backend/radio/services/resolution.py`, `backend/radio/services/recommend.py`,
  `backend/radio/services/spotify.py`, `backend/tests/unit/test_radio_resolution.py`.
- Commands: `python manage.py test tests.unit.test_radio_resolution tests.unit.test_radio_recommend tests.unit.test_radio_pick_quality`.
- Risks: serve-time searches spend the Spotify developer quota shared with sign-in. Mitigated by the per-call
  cap, the negative cache, the existing request budget and circuit breaker, and early stop once enough picks resolve.
- Mode: `ITERATIVE`.

## Handoff

- Completed (2026-11-29, branch `juke-app/radio-serve-time-resolution` from `integration/juke-app`):
  `radio/services/resolution.py` (resolver + passive linking), `spotify.search_isrc` (exact-ISRC search that
  returns `None` when Spotify can't answer), passive hooks in `spotify.get_tracks` and `spotify.search`,
  `mlcore_track_ids(..., need=)` wired to the resolver (radio needs `2 × target`, crate needs `limit`).
  `spotify_ids_for_canonical` moved to `resolution` and is re-exported from `recommend`.
  12 new tests in `tests/unit/test_radio_resolution.py`; the 128 existing radio tests pass; ruff clean.
  Validated on a local PG14 cluster with Django 5.2 (no Docker on Uranus).
- Policy difference from the hydration worker: hydration marks an ISRC with several Spotify candidates
  `ambiguous` and writes nothing. Serve-time lookup plays the most popular exact-ISRC match and stores it
  with confidence 0.9. Neptune's hydration export (2026-11-29) shows 142,759 `ambiguous` ISRCs next to
  316,329 `matched` and 109,190 `no_match`, so this recovers roughly a quarter of attempted ISRCs.
- Review (PR #265, 2026-11-30), fixed in d6e5401:
  - Searches start only if one can finish (`REQUEST_TIMEOUT_SECONDS`) before the request budget minus the
    caller's `reserve` (crate keeps `reserve=0`).
  - Lookup answers live in a new `shared` cache: Redis db 1 of the Celery broker by default (`SHARED_CACHE_URL`
    overrides), per process under `manage.py test` or without Redis; an unreachable cache is treated as empty.
  - Matches whose Spotify ID belongs to another item are cached as hits (`RADIO_SERVE_HIT_TTL_SECONDS`, 30 days).
  - `need` counts distinct Spotify IDs; results hold one pick per track at its best rank.
  - 18 tests in `test_radio_resolution.py`; 156 radio tests pass.
- Baseline before deploy (Neptune, 1% sample): Spotify alias covers 3.2% of plays, ISRC alias 30.2%, MBID 43.4%.
- Next: deploy to the Neptune dev stack and watch the `Radio lookup:` log line for lookups per batch and hit
  rate; re-run the coverage export after a few weeks to see the Spotify share move.
- Blockers: none.
