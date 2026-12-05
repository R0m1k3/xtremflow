import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/playlist_scope.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'dart:convert';

/// Watch history state - tracks which content has been watched
class WatchHistory {
  /// Set of watched movie IDs
  final Set<String> watchedMovies;

  /// Set of watched episode IDs (format: seriesId_seasonNum_episodeNum)
  final Set<String> watchedEpisodes;

  const WatchHistory({
    this.watchedMovies = const <String>{},
    this.watchedEpisodes = const <String>{},
  });

  WatchHistory copyWith({
    Set<String>? watchedMovies,
    Set<String>? watchedEpisodes,
  }) {
    return WatchHistory(
      watchedMovies: watchedMovies ?? this.watchedMovies,
      watchedEpisodes: watchedEpisodes ?? this.watchedEpisodes,
    );
  }

  /// Check if a movie has been watched
  bool isMovieWatched(String movieId) => watchedMovies.contains(movieId);

  /// Check if an episode has been watched
  bool isEpisodeWatched(String episodeId) =>
      watchedEpisodes.contains(episodeId);

  /// Generate episode key
  static String episodeKey(String seriesId, int seasonNum, int episodeNum) {
    return '${seriesId}_${seasonNum}_$episodeNum';
  }
}

/// Watch history notifier with persistence
class WatchHistoryNotifier extends StateNotifier<WatchHistory> {
  static const String moviesKey = 'watch_history_movies';
  static const String episodesKey = 'watch_history_episodes';

  SharedPreferences? _prefs;
  late final void Function() _unsubscribe;

  WatchHistoryNotifier() : super(const WatchHistory()) {
    _unsubscribe = onPlaylistChange(_loadHistory);
    _loadHistory();
  }

  /// « Vu » de l'IPTV active ([PlaylistScope]).
  String _key(String base) =>
      PlaylistScope.key(base, PlaylistScope.current.value);

  Future<void> _loadHistory() async {
    final playlist = PlaylistScope.current.value;
    try {
      final prefs = _prefs ??= await SharedPreferences.getInstance();
      await PlaylistScope.adoptLegacy(prefs, moviesKey, playlist);
      await PlaylistScope.adoptLegacy(prefs, episodesKey, playlist);
      if (!mounted || playlist != PlaylistScope.current.value) return;

      Set<String> read(String base) {
        final raw = prefs.getString(_key(base));
        return raw == null
            ? <String>{}
            : Set<String>.from(jsonDecode(raw) as List);
      }

      state = WatchHistory(
        watchedMovies: read(moviesKey),
        watchedEpisodes: read(episodesKey),
      );
    } catch (e) {
      debugPrint('Historique « vu » illisible : $e');
    }
  }

  Future<void> _save(String base, Set<String> values) async {
    final key = _key(base);
    final encoded = jsonEncode(values.toList());
    try {
      _prefs ??= await SharedPreferences.getInstance();
      await _prefs?.setString(key, encoded);
    } catch (e) {
      debugPrint('Historique « vu » non enregistré : $e');
    }
  }

  Future<void> _saveMovies() => _save(moviesKey, state.watchedMovies);

  Future<void> _saveEpisodes() => _save(episodesKey, state.watchedEpisodes);

  @override
  void dispose() {
    _unsubscribe();
    super.dispose();
  }

  /// Mark a movie as watched
  void markMovieWatched(String movieId) {
    final newSet = Set<String>.from(state.watchedMovies)..add(movieId);
    state = state.copyWith(watchedMovies: newSet);
    _saveMovies();
  }

  /// Mark a movie as unwatched
  void markMovieUnwatched(String movieId) {
    final newSet = Set<String>.from(state.watchedMovies)..remove(movieId);
    state = state.copyWith(watchedMovies: newSet);
    _saveMovies();
  }

  /// Toggle movie watched status
  void toggleMovieWatched(String movieId) {
    if (state.isMovieWatched(movieId)) {
      markMovieUnwatched(movieId);
    } else {
      markMovieWatched(movieId);
    }
  }

  /// Mark an episode as watched
  void markEpisodeWatched(String episodeKey) {
    final newSet = Set<String>.from(state.watchedEpisodes)..add(episodeKey);
    state = state.copyWith(watchedEpisodes: newSet);
    _saveEpisodes();
  }

  /// Mark an episode as unwatched
  void markEpisodeUnwatched(String episodeKey) {
    final newSet = Set<String>.from(state.watchedEpisodes)..remove(episodeKey);
    state = state.copyWith(watchedEpisodes: newSet);
    _saveEpisodes();
  }

  /// Toggle episode watched status
  void toggleEpisodeWatched(String episodeKey) {
    if (state.isEpisodeWatched(episodeKey)) {
      markEpisodeUnwatched(episodeKey);
    } else {
      markEpisodeWatched(episodeKey);
    }
  }

  /// Clear all watch history
  void clearAll() {
    state = const WatchHistory();
    _saveMovies();
    _saveEpisodes();
  }
}

/// Provider for watch history
final watchHistoryProvider =
    StateNotifierProvider<WatchHistoryNotifier, WatchHistory>((ref) {
      return WatchHistoryNotifier();
    });
