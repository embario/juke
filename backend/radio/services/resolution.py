"""Canonical item → Spotify track resolution for radio, done when picks are served.

MLCore ranks canonical items (``juke_id``); radio plays Spotify tracks. Instead of hydrating the whole
catalogue ahead of time, radio resolves only the picks it is about to serve:

1. an active ``spotify``/``track`` alias already on the item (no API call);
2. otherwise the item's ISRC alias → a Spotify ``isrc:`` search, capped per call and kept inside the
   request budget minus the caller's reserve;
3. otherwise the pick is skipped and the next candidate is used.

Every match is stored as a ``spotify``/``track`` alias, so each track is looked up once. A match whose
Spotify ID already belongs to another canonical item is not repointed; it is remembered in the shared
cache instead, like misses, so it is not searched again. The shared cache is Redis when configured
(``CACHES['shared']``), so every Gunicorn worker sees the same answers and they survive restarts.

Passive collection: Spotify track objects that radio already fetches carry ``external_ids.isrc``.
:func:`link_spotify_items` links those Spotify IDs to the canonical item that owns the ISRC, at no
extra API cost. Neither path ever raises into the request.
"""
from __future__ import annotations

import logging
from typing import Dict, Iterable, List, Optional, Sequence

from django.conf import settings
from django.core.cache import caches
from django.db import DatabaseError, IntegrityError, transaction

from mlcore.models import CanonicalItemAlias
from mlcore.services.canonical_items import canonical_item_alias_uuid
from mlcore.services.provider_hydration import normalize_isrc
from radio.services import spotify

logger = logging.getLogger(__name__)

SERVE_LOOKUPS = int(getattr(settings, 'RADIO_SERVE_LOOKUPS', 3))
MISS_TTL_SECONDS = int(getattr(settings, 'RADIO_SERVE_MISS_TTL_SECONDS', 7 * 24 * 3600))
HIT_TTL_SECONDS = int(getattr(settings, 'RADIO_SERVE_HIT_TTL_SECONDS', 30 * 24 * 3600))
SERVE_SOURCE_VERSION = 'radio-serve-v1'
PASSIVE_SOURCE_VERSION = 'radio-passive-v1'
MAX_PASSIVE_ITEMS = 200
_MISS_PREFIX = 'radio:resolve:v1:miss'
_HIT_PREFIX = 'radio:resolve:v1:hit'
SHARED_CACHE = 'shared'


def spotify_ids_for_canonical(canonical_ids: Sequence[str]) -> Dict[str, Dict]:
    """canonical_item_id → {spotifyId, evidence}. Uses the canonical_item index only.

    Filtering source/resource_type/status in SQL makes Postgres pick the (source,
    resource_type, source_id) index and scan every Spotify track alias (measured ~280k
    rows on neptune); looking up by canonical_item_id touches a handful of rows, so the
    remaining predicates are applied in Python.
    """
    if not canonical_ids:
        return {}
    rows = CanonicalItemAlias.objects.filter(canonical_item_id__in=list(canonical_ids)).values_list(
        'canonical_item_id', 'source', 'resource_type', 'status', 'source_id', 'confidence', 'metadata')
    best: Dict[str, tuple] = {}
    for canonical_id, source, resource_type, status, source_id, confidence, metadata in rows:
        if source != 'spotify' or resource_type != 'track' or status != 'active':
            continue
        key = str(canonical_id)
        if key not in best or confidence > best[key][0]:
            best[key] = (confidence, source_id, metadata or {})
    return {key: {'spotifyId': value[1], 'evidence': (value[2].get('evidence') or {})} for key, value in best.items()}


def isrcs_for_canonical(canonical_ids: Sequence[str]) -> Dict[str, str]:
    """canonical_item_id → one active ISRC alias (the lowest, for a stable choice)."""
    if not canonical_ids:
        return {}
    rows = CanonicalItemAlias.objects.filter(canonical_item_id__in=list(canonical_ids)).values_list(
        'canonical_item_id', 'source', 'resource_type', 'status', 'source_id')
    found: Dict[str, str] = {}
    for canonical_id, source, resource_type, status, source_id in rows:
        if source != 'isrc' or resource_type != 'recording' or status != 'active':
            continue
        key = str(canonical_id)
        isrc = normalize_isrc(source_id)
        if isrc and (key not in found or isrc < found[key]):
            found[key] = isrc
    return found


def _miss_key(canonical_id: str) -> str:
    return f'{_MISS_PREFIX}:{canonical_id}'


def _hit_key(canonical_id: str) -> str:
    return f'{_HIT_PREFIX}:{canonical_id}'


def _cache():
    return caches[SHARED_CACHE] if SHARED_CACHE in settings.CACHES else caches['default']


def _cache_get_many(keys: List[str]) -> Dict:
    """Cached lookup answers; an unreachable cache just means nothing is cached."""
    if not keys:
        return {}
    try:
        return _cache().get_many(keys)
    except Exception as exc:  # Redis down must not break playback
        logger.warning('Radio lookup cache unavailable: %s', exc)
        return {}


def _cache_set(key: str, value, timeout: int) -> None:
    try:
        _cache().set(key, value, timeout)
    except Exception as exc:
        logger.warning('Radio lookup cache unavailable: %s', exc)


def item_isrc(item: Dict) -> str:
    return normalize_isrc((item.get('external_ids') or {}).get('isrc')) if isinstance(item, dict) else ''


def evidence_for(item: Dict, isrc: str) -> Dict:
    """Alias evidence in the shape the hydration worker writes (``radio.recommend`` reads it as a fallback)."""
    return {
        'track_id': item['id'],
        'uri': item.get('uri') or f"spotify:track:{item['id']}",
        'isrc': isrc,
        'name': item.get('name') or '',
        'artists': [artist.get('name') or '' for artist in item.get('artists') or [] if isinstance(artist, dict)],
        'duration_ms': item.get('duration_ms'),
        'popularity': item.get('popularity'),
    }


def _alias_row(canonical_id: str, item: Dict, isrc: str, *, source_version: str, confidence: float,
               resolved_by: str) -> CanonicalItemAlias:
    return CanonicalItemAlias(
        id=canonical_item_alias_uuid(source='spotify', resource_type='track', source_id=item['id']),
        canonical_item_id=canonical_id,
        source='spotify',
        resource_type='track',
        source_id=item['id'],
        confidence=confidence,
        source_version=source_version,
        status='active',
        metadata={
            'spotify_uri': item.get('uri') or f"spotify:track:{item['id']}",
            'match_source': 'isrc',
            'match_isrc': isrc,
            'resolved_by': resolved_by,
            'evidence': evidence_for(item, isrc),
        },
    )


def _store_match(canonical_id: str, item: Dict, isrc: str, *, candidates: int) -> bool:
    """Write the Spotify alias unless that Spotify ID already belongs to another canonical item.

    Returns whether ``canonical_id`` now has the alias (False: owned elsewhere, or the write failed).
    """
    try:
        with transaction.atomic():
            owner = CanonicalItemAlias.objects.filter(
                source='spotify', resource_type='track', source_id=item['id']).values_list('canonical_item_id', flat=True).first()
            if owner is not None:
                if str(owner) != canonical_id:
                    logger.info('Radio lookup: Spotify %s already aliased to %s, not %s', item['id'], owner, canonical_id)
                return str(owner) == canonical_id
            _alias_row(canonical_id, item, isrc, source_version=SERVE_SOURCE_VERSION,
                       confidence=1.0 if candidates == 1 else 0.9, resolved_by='radio_serve').save(force_insert=True)
            return True
    except (IntegrityError, DatabaseError) as exc:  # a concurrent writer won, or the DB hiccuped: still serve it
        logger.warning('Radio lookup could not store Spotify alias %s for %s: %s', item.get('id'), canonical_id, exc)
        return False


def _best(items: List[Dict]) -> Dict:
    """The most popular exact-ISRC match (ties keep Spotify's order)."""
    return max(items, key=lambda item: item.get('popularity') or 0)


def _distinct(ids: List[str], found: Dict[str, Dict]) -> Dict[str, Dict]:
    """Resolved picks in rank order, one per Spotify ID (the best-ranked occurrence wins)."""
    result: Dict[str, Dict] = {}
    served: set = set()
    for canonical_id in ids:
        pick = found.get(canonical_id)
        if pick and pick['spotifyId'] not in served:
            served.add(pick['spotifyId'])
            result[canonical_id] = pick
    return result


def _lookup_fits(reserve: float) -> bool:
    """Whether one more search can finish before the budget minus the caller's reserve runs out."""
    left = spotify.remaining()
    return left is None or left - reserve >= spotify.REQUEST_TIMEOUT_SECONDS


def resolve_spotify(canonical_ids: Sequence[str], *, need: Optional[int] = None,
                    max_lookups: Optional[int] = None, reserve: float = 0.0) -> Dict[str, Dict]:
    """canonical_item_id → {spotifyId, evidence}, in rank order and distinct by Spotify ID.

    Lookups go to the best-ranked unresolved items first and stop once ``need`` distinct Spotify
    tracks ranked at or above them are resolved, after ``max_lookups`` searches, when Spotify can't
    answer, or when a search could not finish (``REQUEST_TIMEOUT_SECONDS``) before the request
    budget minus ``reserve`` seconds, which callers keep for their own fallbacks.
    """
    ids = [str(canonical_id) for canonical_id in dict.fromkeys(canonical_ids) if canonical_id]
    found = spotify_ids_for_canonical(ids)
    need = len(ids) if need is None else need
    max_lookups = SERVE_LOOKUPS if max_lookups is None else max_lookups
    misses = [canonical_id for canonical_id in ids if canonical_id not in found]
    if not misses or max_lookups <= 0:
        return _distinct(ids, found)

    isrcs = isrcs_for_canonical(misses)
    cached = _cache_get_many([key for canonical_id in misses if canonical_id in isrcs
                              for key in (_hit_key(canonical_id), _miss_key(canonical_id))])
    for canonical_id in misses:
        hit = cached.get(_hit_key(canonical_id))
        if isinstance(hit, dict) and hit.get('spotifyId'):
            found[canonical_id] = hit
    served: set = set()
    lookups = 0
    for canonical_id in ids:
        if canonical_id in found:
            served.add(found[canonical_id]['spotifyId'])
            continue
        if len(served) >= need or lookups >= max_lookups:
            break
        isrc = isrcs.get(canonical_id)
        if not isrc or _miss_key(canonical_id) in cached:
            continue
        if not _lookup_fits(reserve):
            spotify.note_trouble('budget')
            break
        lookups += 1
        items = spotify.search_isrc(isrc)
        if items is None:  # Spotify unavailable or out of budget: stop asking
            break
        if not items:
            _cache_set(_miss_key(canonical_id), 1, MISS_TTL_SECONDS)
            continue
        best = _best(items)
        pick = {'spotifyId': best['id'], 'evidence': evidence_for(best, isrc)}
        if not _store_match(canonical_id, best, isrc, candidates=len(items)):
            _cache_set(_hit_key(canonical_id), pick, HIT_TTL_SECONDS)
        track = spotify.track_payload(best)
        if track:
            spotify.remember_tracks([track])
        found[canonical_id] = pick
        served.add(best['id'])
    if lookups:
        logger.info('Radio lookup: %d Spotify searches for %d unresolved picks', lookups, len(misses))
    return _distinct(ids, found)


def link_spotify_items(items: Iterable[Optional[Dict]]) -> int:
    """Link Spotify track objects to the canonical items that own their ISRCs. Returns aliases written.

    Only fills gaps: a Spotify ID that already has an alias is never moved, and an ISRC with no
    canonical owner is ignored. Never raises.
    """
    try:
        pairs: Dict[str, tuple] = {}
        for item in items:
            if not isinstance(item, dict) or not item.get('id'):
                continue
            isrc = item_isrc(item)
            if isrc:
                pairs.setdefault(item['id'], (isrc, item))
            if len(pairs) >= MAX_PASSIVE_ITEMS:
                break
        if not pairs:
            return 0
        with transaction.atomic():
            known = set(CanonicalItemAlias.objects.filter(
                source='spotify', resource_type='track', source_id__in=list(pairs)).values_list('source_id', flat=True))
            todo = {track_id: value for track_id, value in pairs.items() if track_id not in known}
            if not todo:
                return 0
            owners = dict(CanonicalItemAlias.objects.filter(
                source='isrc', resource_type='recording', status='active',
                source_id__in={isrc for isrc, _ in todo.values()}).values_list('source_id', 'canonical_item_id'))
            rows = [
                _alias_row(str(owners[isrc]), item, isrc, source_version=PASSIVE_SOURCE_VERSION, confidence=1.0,
                           resolved_by='radio_passive')
                for isrc, item in todo.values() if isrc in owners
            ]
            if rows:
                CanonicalItemAlias.objects.bulk_create(rows, ignore_conflicts=True)
            return len(rows)
    except Exception as exc:  # passive collection must never break playback
        logger.warning('Radio passive Spotify ID collection failed: %s', exc)
        return 0
