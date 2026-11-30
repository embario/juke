"""Serve-time Spotify ID lookups and passive ID collection for radio picks."""
import uuid
from unittest import mock

from django.core.cache import cache, caches
from django.test import TestCase

from mlcore.models import CanonicalItem, CanonicalItemAlias
from radio.services import recommend, resolution, spotify
from tests.radio_support import FakeSpotify, canonical_with_alias, engine_response, sp_track

ENGINE = 'recommender.services.client.fetch_identity_recommendations'


def canonical_with_isrc(isrc):
    item = CanonicalItem.objects.create(id=uuid.uuid4(), item_type='recording_mbid', canonical_key=f'test:{uuid.uuid4()}')
    CanonicalItemAlias.objects.create(canonical_item=item, source='isrc', resource_type='recording', source_id=isrc)
    return item


def isrc_track(track_id, isrc, popularity=50, **kwargs):
    return {**sp_track(track_id, **kwargs), 'external_ids': {'isrc': isrc}, 'popularity': popularity}


def spotify_alias(track_id):
    return CanonicalItemAlias.objects.filter(source='spotify', resource_type='track', source_id=track_id).first()


class ResolutionTestCase(TestCase):
    def setUp(self):
        cache.clear()
        resolution._cache().clear()
        self.fake = FakeSpotify()
        patcher = mock.patch('radio.services.spotify.get_client', return_value=self.fake)
        patcher.start()
        self.addCleanup(patcher.stop)

    def searches(self):
        return [call[1] for call in self.fake.called('search')]


class ServeTimeLookupTests(ResolutionTestCase):
    def test_pick_with_only_an_isrc_is_looked_up_served_and_stored(self):
        item = canonical_with_isrc('USRC10000001')
        self.fake.search_results['isrc:USRC10000001'] = [isrc_track('sp-new', 'USRC10000001')]

        found = resolution.resolve_spotify([str(item.id)])

        self.assertEqual(found[str(item.id)]['spotifyId'], 'sp-new')
        self.assertEqual(found[str(item.id)]['evidence']['isrc'], 'USRC10000001')
        alias = spotify_alias('sp-new')
        self.assertEqual(alias.canonical_item_id, item.id)
        self.assertEqual((alias.source_version, alias.confidence), ('radio-serve-v1', 1.0))
        self.assertEqual(alias.metadata['match_isrc'], 'USRC10000001')
        # The match is now a stored alias and a cached track: no further Spotify calls.
        self.assertEqual(resolution.resolve_spotify([str(item.id)])[str(item.id)]['spotifyId'], 'sp-new')
        spotify.get_tracks(['sp-new'])
        self.assertEqual((len(self.searches()), self.fake.called('tracks')), (1, []))

    def test_most_popular_exact_isrc_match_wins_and_lower_confidence_when_several(self):
        item = canonical_with_isrc('USRC10000002')
        self.fake.search_results['isrc:USRC10000002'] = [
            isrc_track('sp-other-isrc', 'GBXXX0000001', popularity=99),
            isrc_track('sp-single', 'USRC10000002', popularity=40),
            isrc_track('sp-album', 'usrc-1000-0002', popularity=70),
        ]
        found = resolution.resolve_spotify([str(item.id)])
        self.assertEqual(found[str(item.id)]['spotifyId'], 'sp-album')
        self.assertEqual(spotify_alias('sp-album').confidence, 0.9)
        self.assertIsNone(spotify_alias('sp-other-isrc'))

    def test_lookups_are_capped_per_call(self):
        items = [canonical_with_isrc(f'USRC1000010{idx}') for idx in range(5)]
        for idx in range(5):
            self.fake.search_results[f'isrc:USRC1000010{idx}'] = [isrc_track(f'sp-{idx}', f'USRC1000010{idx}')]
        found = resolution.resolve_spotify([str(item.id) for item in items], max_lookups=3)
        self.assertEqual(len(self.searches()), 3)
        self.assertEqual([found[key]['spotifyId'] for key in found], ['sp-0', 'sp-1', 'sp-2'])

    def test_no_lookup_once_enough_better_ranked_picks_are_playable(self):
        playable = [canonical_with_alias(f'sp-ready-{idx}') for idx in range(3)]
        unresolved = canonical_with_isrc('USRC10000200')
        found = resolution.resolve_spotify([str(item.id) for item in playable + [unresolved]], need=3)
        self.assertEqual(self.searches(), [])
        self.assertEqual(len(found), 3)

    def test_better_ranked_unresolved_pick_is_looked_up_even_when_later_ones_are_playable(self):
        unresolved = canonical_with_isrc('USRC10000300')
        playable = [canonical_with_alias(f'sp-ready-{idx}') for idx in range(3)]
        self.fake.search_results['isrc:USRC10000300'] = [isrc_track('sp-top', 'USRC10000300')]
        found = resolution.resolve_spotify([str(item.id) for item in [unresolved] + playable], need=3)
        self.assertEqual(list(found)[0], str(unresolved.id))
        self.assertEqual(found[str(unresolved.id)]['spotifyId'], 'sp-top')

    def test_miss_is_cached(self):
        item = canonical_with_isrc('USRC10000400')
        self.assertEqual(resolution.resolve_spotify([str(item.id)]), {})
        self.assertEqual(resolution.resolve_spotify([str(item.id)]), {})
        self.assertEqual(self.searches(), ['isrc:USRC10000400'])

    def test_unavailable_spotify_stops_lookups_without_caching_a_miss(self):
        items = [canonical_with_isrc('USRC10000500'), canonical_with_isrc('USRC10000501')]
        with mock.patch('radio.services.spotify.get_client', return_value=None):
            self.assertEqual(resolution.resolve_spotify([str(item.id) for item in items]), {})
        self.fake.search_results['isrc:USRC10000500'] = [isrc_track('sp-back', 'USRC10000500')]
        self.assertEqual(resolution.resolve_spotify([str(items[0].id)])[str(items[0].id)]['spotifyId'], 'sp-back')

    def test_spotify_id_owned_by_another_item_is_served_but_not_moved(self):
        owner = canonical_with_alias('sp-taken')
        item = canonical_with_isrc('USRC10000600')
        self.fake.search_results['isrc:USRC10000600'] = [isrc_track('sp-taken', 'USRC10000600')]
        found = resolution.resolve_spotify([str(item.id)])
        self.assertEqual(found[str(item.id)]['spotifyId'], 'sp-taken')
        self.assertEqual(spotify_alias('sp-taken').canonical_item_id, owner.id)

    def test_conflicting_match_is_remembered_and_not_searched_again(self):
        canonical_with_alias('sp-taken')
        item = canonical_with_isrc('USRC10000610')
        self.fake.search_results['isrc:USRC10000610'] = [isrc_track('sp-taken', 'USRC10000610')]
        resolution.resolve_spotify([str(item.id)])
        found = resolution.resolve_spotify([str(item.id)])
        self.assertEqual(found[str(item.id)]['spotifyId'], 'sp-taken')
        self.assertEqual(self.searches(), ['isrc:USRC10000610'])

    def test_need_counts_distinct_spotify_tracks(self):
        owner = canonical_with_alias('sp-shared')
        duplicate = canonical_with_isrc('USRC10000620')
        other = canonical_with_isrc('USRC10000621')
        self.fake.search_results['isrc:USRC10000620'] = [isrc_track('sp-shared', 'USRC10000620')]
        self.fake.search_results['isrc:USRC10000621'] = [isrc_track('sp-other', 'USRC10000621')]
        found = resolution.resolve_spotify([str(owner.id), str(duplicate.id), str(other.id)], need=2)
        self.assertEqual([pick['spotifyId'] for pick in found.values()], ['sp-shared', 'sp-other'])
        self.assertEqual(list(found), [str(owner.id), str(other.id)])

    def test_mlcore_track_ids_returns_each_track_once(self):
        owner = canonical_with_alias('sp-shared')
        duplicate = canonical_with_isrc('USRC10000630')
        self.fake.search_results['isrc:USRC10000630'] = [isrc_track('sp-shared', 'USRC10000630')]
        with mock.patch(ENGINE, return_value=engine_response(owner, duplicate)):
            pairs = recommend.mlcore_track_ids('cooccurrence', ['seed'], [], 10, reserve=0)
        self.assertEqual([track_id for track_id, _ in pairs], ['sp-shared'])

    def test_lookups_leave_the_callers_reserve(self):
        item = canonical_with_isrc('USRC10000640')
        self.fake.search_results['isrc:USRC10000640'] = [isrc_track('sp-late', 'USRC10000640')]
        with spotify.budget(spotify.REQUEST_TIMEOUT_SECONDS + 1):
            self.assertEqual(resolution.resolve_spotify([str(item.id)], reserve=2), {})
            self.assertIn('budget', spotify.troubles())
        self.assertEqual(self.searches(), [])
        with spotify.budget(spotify.REQUEST_TIMEOUT_SECONDS + 1):
            found = resolution.resolve_spotify([str(item.id)], reserve=0)
        self.assertEqual(found[str(item.id)]['spotifyId'], 'sp-late')

    def test_unreachable_cache_does_not_stop_lookups(self):
        item = canonical_with_isrc('USRC10000650')
        self.fake.search_results['isrc:USRC10000650'] = [isrc_track('sp-ok', 'USRC10000650')]
        broken = mock.Mock(get_many=mock.Mock(side_effect=ConnectionError('redis down')),
                           set=mock.Mock(side_effect=ConnectionError('redis down')))
        with mock.patch.object(resolution, '_cache', return_value=broken):
            found = resolution.resolve_spotify([str(item.id)])
        self.assertEqual(found[str(item.id)]['spotifyId'], 'sp-ok')

    def test_lookup_answers_live_in_the_shared_cache(self):
        self.assertIs(resolution._cache(), caches['shared'])

    def test_mlcore_picks_without_aliases_are_no_longer_dropped(self):
        ready = canonical_with_alias('sp-ready')
        looked_up = canonical_with_isrc('USRC10000700')
        no_isrc = CanonicalItem.objects.create(id=uuid.uuid4(), item_type='recording_mbid', canonical_key='test:no-isrc')
        self.fake.search_results['isrc:USRC10000700'] = [isrc_track('sp-looked-up', 'USRC10000700')]
        with mock.patch(ENGINE, return_value=engine_response(looked_up, no_isrc, ready)):
            pairs = recommend.mlcore_track_ids('cooccurrence', ['seed'], [], 10)
        self.assertEqual([track_id for track_id, _ in pairs], ['sp-looked-up', 'sp-ready'])


class PassiveCollectionTests(ResolutionTestCase):
    def test_tracks_already_fetched_link_to_the_isrc_owner(self):
        owned = canonical_with_isrc('USRC20000001')
        self.fake.add(isrc_track('sp-a', 'USRC20000001'), isrc_track('sp-b', 'USRC29999999'), sp_track('sp-c'))
        spotify.get_tracks(['sp-a', 'sp-b', 'sp-c'])
        alias = spotify_alias('sp-a')
        self.assertEqual((alias.canonical_item_id, alias.source_version), (owned.id, 'radio-passive-v1'))
        self.assertIsNone(spotify_alias('sp-b'))  # ISRC with no canonical owner
        self.assertIsNone(spotify_alias('sp-c'))  # no ISRC at all

    def test_search_results_are_collected_and_existing_aliases_never_move(self):
        canonical_with_isrc('USRC20000002')
        first_owner = canonical_with_alias('sp-existing')
        self.fake.search_results['late night'] = [isrc_track('sp-existing', 'USRC20000002'),
                                                  isrc_track('sp-fresh', 'USRC20000002')]
        spotify.search_tracks('late night')
        self.assertEqual(spotify_alias('sp-existing').canonical_item_id, first_owner.id)
        self.assertEqual(spotify_alias('sp-fresh').source_version, 'radio-passive-v1')

    def test_collection_failure_never_breaks_playback(self):
        canonical_with_isrc('USRC20000003')
        self.fake.add(isrc_track('sp-d', 'USRC20000003'))
        with mock.patch.object(resolution.CanonicalItemAlias.objects, 'filter', side_effect=RuntimeError('db down')):
            tracks = spotify.get_tracks(['sp-d'])
        self.assertEqual(list(tracks), ['sp-d'])
        self.assertIsNone(spotify_alias('sp-d'))
