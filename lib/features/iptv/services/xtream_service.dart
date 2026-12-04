import 'dart:async';
import 'dart:convert';
import 'dart:html' as html;

import 'package:dio/dio.dart';
import 'package:dio_cache_interceptor/dio_cache_interceptor.dart';
import 'package:flutter/foundation.dart';

import '../../../core/models/playlist_config.dart';
import '../../../core/models/iptv_models.dart';
import '../models/xtream_models.dart' as xm;
import '../utils/catalogue.dart';
import '../../../core/api/authed_http.dart';
import '../../../core/api/session_events.dart';

/// Limiteur de concurrence minimal (pas de dépendance supplémentaire).
class _Semaphore {
  _Semaphore(this.max);

  final int max;
  int _current = 0;
  final List<Completer<void>> _waiters = [];

  Future<void> acquire() {
    if (_current < max) {
      _current++;
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _waiters.add(completer);
    return completer.future;
  }

  void release() {
    if (_waiters.isNotEmpty) {
      _waiters.removeAt(0).complete();
    } else {
      _current--;
    }
  }
}

/// Xtream Codes API Service
///
/// Handles all communication with Xtream API servers
class XtreamService {
  /// Une grille de chaînes déclenche un appel EPG par tuile visible — une
  /// trentaine de requêtes simultanées vers `player_api.php`. Beaucoup de
  /// panneaux Xtream limitent le débit et répondent en erreur au-delà de
  /// quelques connexions parallèles, ce qui vide l'EPG de toute la grille.
  /// On sérialise donc par petits paquets.
  static final _Semaphore _epgGate = _Semaphore(3);

  /// Cache mémoire du guide, partagé par toutes les instances.
  ///
  /// Une grille de chaînes reconstruit ses tuiles à chaque défilement et
  /// redemandait le guide à chaque fois. Sur une playlist de 500 chaînes, le
  /// limiteur de débit du backend (200 requêtes par minute et par IP) coupait
  /// la grille en 429 au bout de quelques écrans. Le backend garde déjà ces
  /// réponses 30 minutes ; ce cache évite d'aller les chercher.
  static final Map<String, _EpgCacheEntry> _epgCache = {};
  static const _epgCacheTtl = Duration(minutes: 10);

  late final Dio _dio;
  late final CacheOptions _cacheOptions;

  PlaylistConfig? _currentPlaylist;

  /// Flag to indicate that a playback is currently loading
  /// Used to throttle background requests (EPG, images)
  bool isPlaybackLoading = false;

  /// Minimum delay for background requests when playback is loading
  static const _throttleDelay = Duration(seconds: 8);

  XtreamService() {
    _dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(seconds: 60),
        sendTimeout: const Duration(seconds: 60),
      ),
    );

    // Setup caching for API responses
    // Use MemCacheStore for in-memory caching
    _cacheOptions = CacheOptions(
      store: MemCacheStore(),
      policy: CachePolicy.forceCache, // Prioritize local cache
      maxStale: const Duration(hours: 1), // Increase to 1h for stability
      priority: CachePriority.high,
    );

    _dio.interceptors.add(DioCacheInterceptor(options: _cacheOptions));

    // Attach the backend session token: the Xtream gateway
    // (/api/xtream-api) requires authentication and injects the IPTV
    // credentials server-side.
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (kIsWeb) {
            final token = html.window.localStorage['auth_token'];
            if (token != null && token.isNotEmpty) {
              options.headers['Authorization'] = 'Bearer $token';
            }
          }
          final playlistId = _currentPlaylist?.id;
          if (playlistId != null && playlistId.isNotEmpty) {
            options.headers['X-Playlist-Id'] = playlistId;
          }
          handler.next(options);
        },
        onError: (error, handler) {
          if (error.response?.statusCode == 401) {
            SessionEvents.notifyExpired();
          }
          handler.next(error);
        },
      ),
    );
  }

  /// GET on the authenticated Xtream gateway. Credentials are injected by
  /// the backend; the client only passes the action and its parameters.
  Future<Response<dynamic>> _apiGet(
    Map<String, String> params, {
    Options? options,
  }) {
    return _dio.get(
      '$_backendBaseUrl/api/xtream-api',
      // `playlist` dans l'URL : le cache HTTP (clé = URL) ne mélange pas
      // les réponses de deux IPTV.
      queryParameters: {
        ...params,
        if (_playlistId != null) 'playlist': _playlistId!,
      },
      options: options ?? Options(extra: _cacheOptions.toExtra()),
    );
  }

  String? _manualBackendUrl;

  /// Get dynamic base URL for the local backend
  /// Priority:
  /// 1. Manual override from settings
  /// 2. Detected origin (Web)
  /// 3. Host machine IP (Emulator)
  String get _backendBaseUrl {
    if (_manualBackendUrl != null && _manualBackendUrl!.isNotEmpty) {
      return _manualBackendUrl!;
    }
    if (kIsWeb) {
      final origin = Uri.base.origin;
      // If we are developing locally on a different port than the backend
      if (origin.contains('localhost') && !origin.contains('8089')) {
        return 'http://localhost:8089';
      }
      // On mobile devices, 'localhost' is the device itself.
      // If origin is localhost but we are on mobile web, it might fail.
      // We assume the user is accessing via an IP or hostname.
      return origin;
    }
    // Android emulator bridge
    return 'http://10.0.2.2:8089';
  }

  String get backendBaseUrl => _backendBaseUrl;

  /// Set manual backend URL override
  void setBackendUrl(String? url) {
    _manualBackendUrl = url;
  }

  /// Update connection timeouts
  void updateTimeouts(int seconds) {
    _dio.options.connectTimeout = Duration(seconds: seconds);
    _dio.options.receiveTimeout = Duration(seconds: seconds);
    _dio.options.sendTimeout = Duration(seconds: seconds);
  }

  /// Initialize connection with a playlist
  void setPlaylist(PlaylistConfig playlist) {
    _currentPlaylist = playlist;
  }

  String? get _playlistId {
    final id = _currentPlaylist?.id;
    return (id == null || id.isEmpty) ? null : id;
  }

  /// Ajoute `playlist=<id>` : le serveur sert alors cette IPTV (lecteur,
  /// hls.js et mpegts.js ne peuvent pas envoyer d'en-tête).
  String _withPlaylist(String url) {
    final id = _playlistId;
    if (id == null) return url;
    final sep = url.contains('?') ? '&' : '?';
    return '$url${sep}playlist=${Uri.encodeQueryComponent(id)}';
  }

  /// Generate stream URL for live TV (HLS)
  /// [quality]: source | high | medium | low (server-side FFmpeg preset)
  String getLiveStreamUrl(String streamId, {String quality = 'high'}) {
    if (_currentPlaylist == null) throw Exception('No playlist configured');
    return _withPlaylist(
      '$_backendBaseUrl/api/live/$streamId/$quality/playlist.m3u8',
    );
  }

  /// Generate stream URL for live TV (Direct MPEG-TS)
  /// Faster zapping on compatible players (mpegts.js)
  String getLiveStreamUrlTs(String streamId) {
    if (_currentPlaylist == null) throw Exception('No playlist configured');
    // Route « turbo » : vidéo copiée, audio réencodé en AAC côté serveur.
    // Le proxy brut ($_backendBaseUrl/api/live/$streamId.ts) livrait l'audio
    // d'origine — AC-3/E-AC-3/MP2 que mpegts.js ne décode pas → chaînes
    // muettes. Il reste utilisé tel quel par le scheduler d'enregistrement.
    return _withPlaylist('$_backendBaseUrl/api/live/$streamId/turbo.ts');
  }

  /// Generate stream URL for VOD (movies)
  /// [quality]: source | high | medium | low (server-side FFmpeg preset)
  String getVodStreamUrl(
    String streamId,
    String containerExtension, {
    String quality = 'high',
  }) {
    if (_currentPlaylist == null) throw Exception('No playlist configured');
    // `ext` : le serveur demande le fichier au panneau sous son extension
    // réelle — un `.mp4` réclamé en `.mkv` est refusé (HTTP 551).
    return _withPlaylist(
      '$_backendBaseUrl/api/vod/$streamId/$quality/playlist.m3u8'
      '${_extQuery(containerExtension, first: true)}',
    );
  }

  String _extQuery(String ext, {required bool first}) {
    final value = ext.trim().toLowerCase();
    if (value.isEmpty) return '';
    return '${first ? '?' : '&'}ext=${Uri.encodeQueryComponent(value)}';
  }

  /// Generate stream URL for series episodes
  String getSeriesStreamUrl(
    String streamId,
    String containerExtension, {
    String quality = 'high',
  }) {
    if (_currentPlaylist == null) throw Exception('No playlist configured');
    return _withPlaylist(
      '$_backendBaseUrl/api/vod/$streamId/$quality/playlist.m3u8?type=series'
      '${_extQuery(containerExtension, first: false)}',
    );
  }

  /// Authenticate and get server info
  Future<Map<String, dynamic>> authenticate() async {
    if (_currentPlaylist == null) throw Exception('No playlist configured');

    try {
      final response = await _apiGet({});

      return response.data as Map<String, dynamic>;
    } catch (e) {
      throw Exception('Authentication failed: $e');
    }
  }

  /// Load categories mapping (category_id -> category_name)
  Future<Map<String, String>> _getLiveCategories() async {
    if (_currentPlaylist == null) throw Exception('No playlist configured');

    try {
      final response = await _apiGet({'action': 'get_live_categories'});

      final List<dynamic> categories = response.data as List<dynamic>;
      final Map<String, String> categoryMap = {};

      for (final cat in categories) {
        final catData = cat as Map<String, dynamic>;
        final id = catData['category_id']?.toString() ?? '';
        final name = catData['category_name']?.toString() ?? 'Unknown';
        if (id.isNotEmpty) {
          categoryMap[id] = name;
        }
      }

      return categoryMap;
    } catch (e) {
      return {}; // Return empty map on error, channels will be "Uncategorized"
    }
  }

  /// Get all live TV channels grouped by category
  ///
  /// Returns a Map where key is category name and value is list of channels
  Future<Map<String, List<Channel>>> getLiveChannels({
    bool refresh = false,
  }) async {
    if (_currentPlaylist == null) throw Exception('No playlist configured');

    final options = refresh
        ? _cacheOptions
              .copyWith(policy: CachePolicy.refreshForceCache)
              .toExtra()
        : _cacheOptions.toExtra();

    try {
      // Parallelize categories and streams fetching
      final results = await Future.wait([
        _getLiveCategories(),
        _apiGet({
          'action': 'get_live_streams',
        }, options: Options(extra: options)),
      ]);

      final categoryMap = results[0] as Map<String, String>;
      final response = results[1] as Response;
      final List<dynamic> streams = response.data as List<dynamic>;
      final groupedChannels = <String, List<Channel>>{};

      for (final streamData in streams) {
        final data = streamData as Map<String, dynamic>;
        final categoryId = data['category_id']?.toString() ?? '';
        final categoryName = categoryMap[categoryId] ?? 'Uncategorized';
        data['category_name'] = categoryName;

        final channel = Channel.fromJson(data);
        groupedChannels.putIfAbsent(categoryName, () => []).add(channel);
      }

      // Save to local cache for instant display next time
      _saveToLocalCache('live_channels', groupedChannels);

      return groupedChannels;
    } catch (e) {
      // Try to return from local cache if network fails
      final cached = _loadFromLocalCache<Channel>(
        'live_channels',
        Channel.fromJson,
      );
      if (cached.isNotEmpty) return cached;
      throw Exception('Failed to fetch live channels: $e');
    }
  }

  /// Met le catalogue en cache, en cédant la place plutôt qu'en saturant.
  ///
  /// Un catalogue pèse plusieurs mégaoctets et il y en a un par IPTV : à deux
  /// playlists, le quota du navigateur était atteint. L'erreur était avalée
  /// ici, mais le stockage restait plein — et toute autre écriture échouait
  /// à son tour, à commencer par celle de l'IPTV sélectionnée, bien plus
  /// importante que ce cache. On purge donc les catalogues des autres IPTV
  /// avant de réessayer, puis on renonce : ils se rechargent depuis le
  /// serveur, le choix d'IPTV, lui, ne se devine pas.
  void _saveToLocalCache(String key, Map<String, dynamic> data) {
    if (!kIsWeb) return;
    final storageKey = 'xtream_cache_${_currentPlaylist?.id}_$key';
    final jsonStr = jsonEncode(data);
    try {
      html.window.localStorage[storageKey] = jsonStr;
      return;
    } catch (_) {}
    try {
      final stale = html.window.localStorage.keys
          .where((k) => k.startsWith('xtream_cache_') && k != storageKey)
          .toList();
      for (final k in stale) {
        html.window.localStorage.remove(k);
      }
      html.window.localStorage[storageKey] = jsonStr;
    } catch (e) {
      debugPrint('Error saving to local cache ($key): $e');
    }
  }

  Map<String, List<T>> _loadFromLocalCache<T>(
    String key,
    T Function(Map<String, dynamic>) fromJson,
  ) {
    if (!kIsWeb) return {};
    try {
      final jsonStr =
          html.window.localStorage['xtream_cache_${_currentPlaylist?.id}_$key'];
      if (jsonStr == null) return {};

      final data = jsonDecode(jsonStr) as Map<String, dynamic>;
      final result = <String, List<T>>{};

      data.forEach((cat, items) {
        if (items is List) {
          result[cat] = items
              .map((i) => fromJson(i as Map<String, dynamic>))
              .toList();
        }
      });
      return result;
    } catch (e) {
      debugPrint('Error loading from local cache ($key): $e');
      return {};
    }
  }

  /// Load VOD categories mapping
  Future<Map<String, String>> _getVodCategories() async {
    if (_currentPlaylist == null) return {};

    try {
      final response = await _apiGet({'action': 'get_vod_categories'});

      final List<dynamic> categories = response.data as List<dynamic>;
      final Map<String, String> categoryMap = {};

      for (final cat in categories) {
        final catData = cat as Map<String, dynamic>;
        final id = catData['category_id']?.toString() ?? '';
        final name = catData['category_name']?.toString() ?? 'Unknown';
        if (id.isNotEmpty) categoryMap[id] = name;
      }

      return categoryMap;
    } catch (e) {
      return {};
    }
  }

  /// Get all VOD items (movies) grouped by category
  Future<Map<String, List<VodItem>>> getVodItems({bool refresh = false}) async {
    if (_currentPlaylist == null) throw Exception('No playlist configured');

    final options = refresh
        ? _cacheOptions
              .copyWith(policy: CachePolicy.refreshForceCache)
              .toExtra()
        : _cacheOptions.toExtra();

    try {
      // Parallelize VOD categories and streams fetching
      final results = await Future.wait([
        _getVodCategories(),
        _apiGet({
          'action': 'get_vod_streams',
        }, options: Options(extra: options)),
      ]);

      final categoryMap = results[0] as Map<String, String>;
      final response = results[1] as Response;

      final List<dynamic> vods = response.data as List<dynamic>;
      final Map<String, List<VodItem>> groupedVods = {};

      for (final vodData in vods) {
        final data = vodData as Map<String, dynamic>;
        final categoryId = data['category_id']?.toString() ?? '';
        final categoryName = categoryMap[categoryId] ?? 'Uncategorized';
        data['category_name'] = categoryName;

        final vod = VodItem.fromJson(data);
        groupedVods.putIfAbsent(categoryName, () => []).add(vod);
      }

      // Save to local cache
      _saveToLocalCache('vod_items', groupedVods);

      return groupedVods;
    } catch (e) {
      // Try to return from local cache if network fails
      final cached = _loadFromLocalCache<VodItem>(
        'vod_items',
        VodItem.fromJson,
      );
      if (cached.isNotEmpty) return cached;
      throw Exception('Failed to fetch VOD items: $e');
    }
  }

  /// Load Series categories mapping
  Future<Map<String, String>> _getSeriesCategories() async {
    if (_currentPlaylist == null) return {};

    try {
      final response = await _apiGet({'action': 'get_series_categories'});

      final List<dynamic> categories = response.data as List<dynamic>;
      final Map<String, String> categoryMap = {};

      for (final cat in categories) {
        final catData = cat as Map<String, dynamic>;
        final id = catData['category_id']?.toString() ?? '';
        final name = catData['category_name']?.toString() ?? 'Unknown';
        if (id.isNotEmpty) categoryMap[id] = name;
      }

      return categoryMap;
    } catch (e) {
      return {};
    }
  }

  /// Get all series grouped by category
  Future<Map<String, List<Series>>> getSeries({bool refresh = false}) async {
    if (_currentPlaylist == null) throw Exception('No playlist configured');

    final options = refresh
        ? _cacheOptions
              .copyWith(policy: CachePolicy.refreshForceCache)
              .toExtra()
        : _cacheOptions.toExtra();

    try {
      // Parallelize Series categories and streams fetching
      final results = await Future.wait([
        _getSeriesCategories(),
        _apiGet({'action': 'get_series'}, options: Options(extra: options)),
      ]);

      final categoryMap = results[0] as Map<String, String>;
      final response = results[1] as Response;

      final List<dynamic> seriesList = response.data as List<dynamic>;
      final Map<String, List<Series>> groupedSeries = {};

      for (final seriesData in seriesList) {
        final data = seriesData as Map<String, dynamic>;
        final categoryId = data['category_id']?.toString() ?? '';
        final categoryName = categoryMap[categoryId] ?? 'Uncategorized';
        data['category_name'] = categoryName;

        final series = Series.fromJson(data);
        groupedSeries.putIfAbsent(categoryName, () => []).add(series);
      }

      // Save to local cache
      _saveToLocalCache('series_items', groupedSeries);

      return groupedSeries;
    } catch (e) {
      // Try to return from local cache if network fails
      final cached = _loadFromLocalCache<Series>(
        'series_items',
        Series.fromJson,
      );
      if (cached.isNotEmpty) return cached;
      throw Exception('Failed to fetch series: $e');
    }
  }

  /// Catalogues préparés (filtrés, France devant), un par type et par
  /// filtre. Un catalogue pèse jusqu'à ~80 Mo chez certains fournisseurs :
  /// trop gros pour le cache HTTP en mémoire, il était retéléchargé à chaque
  /// page de 100. On le garde ici une heure, comme le cache HTTP.
  final Map<String, ({DateTime at, List<Map<String, dynamic>> items})>
  _catalogues = {};
  final Map<String, Future<List<Map<String, dynamic>>>> _cataloguesLoading = {};
  static const _catalogueTtl = Duration(hours: 1);

  Future<List<Map<String, dynamic>>> _catalogue(
    String action,
    Future<Map<String, String>> Function() categories,
    List<String> keywords,
  ) {
    final key = '$action|${keywords.join(',')}';
    final cached = _catalogues[key];
    if (cached != null &&
        DateTime.now().difference(cached.at) < _catalogueTtl) {
      return Future.value(cached.items);
    }
    return _cataloguesLoading[key] ??= () async {
      try {
        final results = await Future.wait([
          categories(),
          _apiGet({'action': action}).then((r) => r.data),
        ]);
        final items = prepareCatalogue(
          results[1] as List<dynamic>,
          results[0] as Map<String, String>,
          keywords: keywords,
        );
        // Un seul catalogue par type : changer de filtre libère l'ancien.
        // Catégories introuvables (erreur passagère) : rien n'est gardé,
        // sinon le filtre écarterait tout pendant une heure.
        if ((results[0] as Map<String, String>).isNotEmpty) {
          _catalogues.removeWhere((k, _) => k.startsWith('$action|'));
          _catalogues[key] = (at: DateTime.now(), items: items);
        }
        return items;
      } finally {
        _cataloguesLoading.remove(key);
      }
    }();
  }

  /// Get movies with pagination support. [keywords] : filtre de catégories
  /// des Réglages, appliqué à tout le catalogue avant la pagination.
  Future<List<xm.Movie>> getMoviesPaginated({
    int offset = 0,
    int limit = 100,
    List<String> keywords = const [],
  }) async {
    if (_currentPlaylist == null) throw Exception('No playlist configured');

    try {
      final items = await _catalogue(
        'get_vod_streams',
        _getVodCategories,
        keywords,
      );
      return cataloguePage(
        items,
        offset,
        limit,
      ).map(xm.Movie.fromJson).toList();
    } catch (e) {
      throw Exception('Failed to fetch movies: $e');
    }
  }

  /// Search movies in the entire catalogue
  Future<List<xm.Movie>> searchMovies(
    String query, {
    List<String> keywords = const [],
  }) async {
    if (_currentPlaylist == null) throw Exception('No playlist configured');
    if (query.isEmpty) return [];

    try {
      final items = await _catalogue(
        'get_vod_streams',
        _getVodCategories,
        keywords,
      );
      final queryLower = query.toLowerCase();
      return items
          .where(
            (m) => (m['name']?.toString() ?? '').toLowerCase().contains(
              queryLower,
            ),
          )
          .take(100)
          .map(xm.Movie.fromJson)
          .toList();
    } catch (e) {
      // Une panne n'est pas « aucun résultat » : l'écran doit pouvoir le dire.
      throw Exception('Recherche de films impossible : $e');
    }
  }

  /// Get series with pagination support (returns flat list). [keywords] :
  /// filtre de catégories des Réglages, appliqué avant la pagination.
  Future<List<xm.Series>> getSeriesPaginated({
    int offset = 0,
    int limit = 100,
    List<String> keywords = const [],
  }) async {
    if (_currentPlaylist == null) throw Exception('No playlist configured');

    try {
      final items = await _catalogue(
        'get_series',
        _getSeriesCategories,
        keywords,
      );
      return cataloguePage(
        items,
        offset,
        limit,
      ).map(xm.Series.fromJson).toList();
    } catch (e) {
      throw Exception('Failed to fetch series: $e');
    }
  }

  /// Search series in the entire catalogue
  Future<List<xm.Series>> searchSeries(
    String query, {
    List<String> keywords = const [],
  }) async {
    if (_currentPlaylist == null) throw Exception('No playlist configured');
    if (query.isEmpty) return [];

    try {
      final items = await _catalogue(
        'get_series',
        _getSeriesCategories,
        keywords,
      );
      final queryLower = query.toLowerCase();
      return items
          .where(
            (s) => (s['name']?.toString() ?? '').toLowerCase().contains(
              queryLower,
            ),
          )
          .take(100)
          .map(xm.Series.fromJson)
          .toList();
    } catch (e) {
      // Une panne n'est pas « aucun résultat » : l'écran doit pouvoir le dire.
      throw Exception('Recherche de séries impossible : $e');
    }
  }

  /// Get series info with seasons and episodes
  Future<xm.SeriesInfo> getSeriesInfo(String seriesId) async {
    if (_currentPlaylist == null) throw Exception('No playlist configured');

    try {
      final response = await _apiGet({
        'action': 'get_series_info',
        'series_id': seriesId,
      });

      return xm.SeriesInfo.fromJson(response.data as Map<String, dynamic>);
    } catch (e) {
      throw Exception('Failed to fetch series info: $e');
    }
  }

  /// Get VOD (movie) info including duration
  ///
  /// Returns detailed movie information including duration in seconds
  Future<int?> getVodDuration(String vodId) async {
    if (_currentPlaylist == null) return null;

    try {
      final response = await _apiGet({
        'action': 'get_vod_info',
        'vod_id': vodId,
      });

      final data = response.data as Map<String, dynamic>;

      // Try to get duration from movie_properties or info
      final movieData = data['movie_data'] as Map<String, dynamic>?;
      final info = data['info'] as Map<String, dynamic>?;

      // Duration can be in different formats: seconds (int), "HH:MM:SS", or minutes
      String? durationStr =
          movieData?['duration']?.toString() ??
          info?['duration']?.toString() ??
          info?['duration_secs']?.toString();

      if (durationStr == null || durationStr.isEmpty) return null;

      // Parse duration - could be "01:30:00" format or seconds
      if (durationStr.contains(':')) {
        // HH:MM:SS format
        final parts = durationStr.split(':');
        if (parts.length == 3) {
          final hours = int.tryParse(parts[0]) ?? 0;
          final minutes = int.tryParse(parts[1]) ?? 0;
          final seconds = int.tryParse(parts[2]) ?? 0;
          return hours * 3600 + minutes * 60 + seconds;
        } else if (parts.length == 2) {
          // MM:SS format
          final minutes = int.tryParse(parts[0]) ?? 0;
          final seconds = int.tryParse(parts[1]) ?? 0;
          return minutes * 60 + seconds;
        }
      }

      // Try parsing as seconds directly
      return int.tryParse(durationStr);
    } catch (e) {
      // Duration is optional, don't fail
      return null;
    }
  }

  /// Get short EPG for a specific stream
  ///
  /// Returns "Now" and "Next" program info
  Future<List<EpgEntry>> getShortEpg(String streamId) async {
    final programmes = await _fetchEpgProgrammes(streamId);
    return programmes
        .map(
          (p) => EpgEntry(
            id: '',
            epgId: '',
            title: p['title']?.toString() ?? '',
            start: p['start']?.toString() ?? '',
            end: p['end']?.toString() ?? '',
            description: p['description']?.toString() ?? '',
            channelId: streamId,
          ),
        )
        .toList();
  }

  /// Get short EPG as ShortEPG object (for EPGWidget)
  Future<xm.ShortEPG> getShortEPG(String streamId) async {
    final programmes = await _fetchEpgProgrammes(streamId);
    if (programmes.isEmpty) return const xm.ShortEPG();

    final now = DateTime.now();
    for (var i = 0; i < programmes.length; i++) {
      final start = DateTime.tryParse('${programmes[i]['start']}');
      final stop = DateTime.tryParse('${programmes[i]['end']}');
      if (start == null || stop == null) continue;
      if (now.isBefore(start) || !now.isBefore(stop)) continue;

      final duration = stop.difference(start).inSeconds;
      return xm.ShortEPG(
        nowPlaying: programmes[i]['title']?.toString(),
        nextPlaying: i + 1 < programmes.length
            ? programmes[i + 1]['title']?.toString()
            : null,
        progress: duration > 0
            ? now.difference(start).inSeconds / duration
            : null,
      );
    }
    return const xm.ShortEPG();
  }

  /// Guide d'une chaîne, servi par le backend `/api/epg/<streamId>`.
  ///
  /// Le client interrogeait auparavant `player_api.php` en direct et devait
  /// donc dupliquer le choix de l'action Xtream, la conversion des fuseaux et
  /// le décodage base64. Le backend fait tout cela une fois, met en cache
  /// 30 minutes pour tous les utilisateurs, et sait basculer sur la source
  /// XMLTV de repli quand le panneau ne rend rien d'actuel — bascule
  /// impossible à faire côté navigateur.
  ///
  /// Les programmes reviennent déjà triés, en ISO-8601 UTC et en clair.
  Future<List<Map<String, dynamic>>> _fetchEpgProgrammes(
    String streamId,
  ) async {
    if (_currentPlaylist == null) throw Exception('No playlist configured');

    if (isPlaybackLoading) {
      debugPrint('[XtreamService] Throttling EPG for $streamId');
      await Future.delayed(_throttleDelay);
    }

    // Cache partagé entre instances : la clé inclut l'IPTV.
    final cacheKey = '${_playlistId ?? ''}|$streamId';
    final cached = _epgCache[cacheKey];
    if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
      return cached.programmes;
    }

    await _epgGate.acquire();
    try {
      final response = await AuthedHttp.get(
        Uri.parse(_withPlaylist('/api/epg/$streamId')),
      );
      if (response.statusCode != 200) {
        debugPrint(
          '[XtreamService] EPG $streamId : HTTP ${response.statusCode}',
        );
        return const [];
      }

      final decoded = json.decode(response.body);
      if (decoded is! Map || decoded['programmes'] is! List) return const [];

      final now = DateTime.now();
      final result = <Map<String, dynamic>>[];
      for (final item in decoded['programmes'] as List) {
        if (item is! Map) continue;
        final end = DateTime.tryParse('${item['end']}');
        // Les appelants prennent le premier élément comme programme courant :
        // laisser passer les programmes terminés afficherait celui d'hier.
        if (end == null || end.isBefore(now)) continue;
        result.add(Map<String, dynamic>.from(item));
        if (result.length >= 8) break;
      }

      _epgCache[cacheKey] = _EpgCacheEntry(
        programmes: result,
        expiresAt: DateTime.now().add(_epgCacheTtl),
      );
      return result;
    } catch (e) {
      // L'EPG reste optionnel : une panne ne doit pas casser la grille.
      debugPrint('[XtreamService] EPG $streamId en échec : $e');
      return const [];
    } finally {
      _epgGate.release();
    }
  }

  /// Dispose resources
  void dispose() {
    _dio.close();
  }
}

class _EpgCacheEntry {
  const _EpgCacheEntry({required this.programmes, required this.expiresAt});

  final List<Map<String, dynamic>> programmes;
  final DateTime expiresAt;
}
