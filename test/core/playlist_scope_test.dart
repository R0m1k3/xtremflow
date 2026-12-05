import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xtremflow/core/services/playlist_scope.dart';
import 'package:xtremflow/features/iptv/providers/favorites_provider.dart';
import 'package:xtremflow/features/iptv/providers/playback_positions_provider.dart';
import 'package:xtremflow/features/iptv/providers/watch_history_provider.dart';

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  setUp(() => PlaylistScope.current.value = null);

  test('clé rangée par IPTV', () {
    expect(PlaylistScope.key('fav', 'a'), 'fav::a');
    expect(PlaylistScope.key('fav', null), 'fav');
    expect(PlaylistScope.key('fav', ''), 'fav');
  });

  test('favoris : séparés par IPTV, anciens repris par chacune', () async {
    SharedPreferences.setMockInitialValues({
      FavoritesNotifier.storageKey: ['10', '20'],
    });
    PlaylistScope.current.value = 'a';
    final favorites = FavoritesNotifier();
    await _settle();
    expect(favorites.state, ['10', '20']);

    await favorites.toggleFavorite('30');
    PlaylistScope.current.value = 'b';
    await _settle();
    expect(favorites.state, ['10', '20'], reason: 'b ne voit pas le 30 de a');

    await favorites.toggleFavorite('10');
    PlaylistScope.current.value = 'a';
    await _settle();
    expect(favorites.state, ['10', '20', '30']);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(FavoritesNotifier.storageKey), ['10', '20']);
    favorites.dispose();
  });

  test('positions de reprise : séparées par IPTV', () async {
    SharedPreferences.setMockInitialValues({
      PlaybackPositionsNotifier.storageKey: jsonEncode({'7': 120.0}),
    });
    PlaylistScope.current.value = 'a';
    final positions = PlaybackPositionsNotifier();
    await _settle();
    expect(positions.state.getPosition('7'), 120);

    positions.savePosition('8', 300, 6000);
    await _settle();
    PlaylistScope.current.value = 'b';
    await _settle();
    expect(positions.state.getPosition('8'), 0);
    expect(positions.state.getPosition('7'), 120);
    positions.dispose();
  });

  test('« vu » : séparé par IPTV', () async {
    SharedPreferences.setMockInitialValues({});
    PlaylistScope.current.value = 'a';
    final history = WatchHistoryNotifier();
    await _settle();
    history.markMovieWatched('5');
    await _settle();
    PlaylistScope.current.value = 'b';
    await _settle();
    expect(history.state.isMovieWatched('5'), isFalse);
    PlaylistScope.current.value = 'a';
    await _settle();
    expect(history.state.isMovieWatched('5'), isTrue);
    history.dispose();
  });
}
