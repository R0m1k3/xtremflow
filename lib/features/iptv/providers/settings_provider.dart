import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/services/settings_api_service.dart';
import '../../auth/providers/auth_provider.dart';

/// Connection timeout presets
enum ConnectionTimeout {
  short, // 60 seconds
  medium, // 180 seconds
  long, // 300 seconds
}

/// Keys for API JSON storage
class _SettingsKeys {
  // Filters
  static const String liveTvFilter = 'filter_live_tv';
  static const String moviesFilter = 'filter_movies';
  static const String seriesFilter = 'filter_series';

  // Streaming settings
  static const String connectionTimeout = 'connection_timeout';
  // Player Display Settings
  static const String livePreview = 'live_preview';
  // Server/GPU Settings
  static const String enableNvidiaGpu = 'enable_nvidia_gpu';
  static const String backendUrl = 'backend_url';
}

/// Settings state for IPTV preferences with persistence
class IptvSettings {
  // Category filters
  final String liveTvCategoryFilter;
  final String moviesCategoryFilter;
  final String seriesCategoryFilter;

  // Streaming settings (Live TV only)
  final ConnectionTimeout connectionTimeout;

  // Player Display Settings

  /// Muted video preview of the focused channel in the Direct tab.
  final bool livePreview;

  // Server/GPU Settings
  final bool enableNvidiaGpu;
  final String backendUrl; // Manual override

  const IptvSettings({
    // Filters
    this.liveTvCategoryFilter = '',
    this.moviesCategoryFilter = '',
    this.seriesCategoryFilter = '',
    // Streaming defaults
    this.connectionTimeout = ConnectionTimeout.medium,
    // Player defaults
    this.livePreview = true,
    // Server/GPU defaults
    this.enableNvidiaGpu = false,
    this.backendUrl = '',
  });

  IptvSettings copyWith({
    String? liveTvCategoryFilter,
    String? moviesCategoryFilter,
    String? seriesCategoryFilter,
    ConnectionTimeout? connectionTimeout,
    bool? livePreview,
    bool? enableNvidiaGpu,
    String? backendUrl,
  }) {
    return IptvSettings(
      liveTvCategoryFilter: liveTvCategoryFilter ?? this.liveTvCategoryFilter,
      moviesCategoryFilter: moviesCategoryFilter ?? this.moviesCategoryFilter,
      seriesCategoryFilter: seriesCategoryFilter ?? this.seriesCategoryFilter,
      connectionTimeout: connectionTimeout ?? this.connectionTimeout,
      livePreview: livePreview ?? this.livePreview,
      enableNvidiaGpu: enableNvidiaGpu ?? this.enableNvidiaGpu,
      backendUrl: backendUrl ?? this.backendUrl,
    );
  }

  /// Get connection timeout in seconds
  int get timeoutSeconds {
    switch (connectionTimeout) {
      case ConnectionTimeout.short:
        return 60;
      case ConnectionTimeout.medium:
        return 180;
      case ConnectionTimeout.long:
        return 300;
    }
  }

  // ===== Filter Methods =====

  static List<String> _parseKeywords(String filter) {
    if (filter.isEmpty) return [];
    return filter
        .split(',')
        .map((s) => s.trim().toUpperCase())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  List<String> get liveTvKeywords => _parseKeywords(liveTvCategoryFilter);
  List<String> get moviesKeywords => _parseKeywords(moviesCategoryFilter);
  List<String> get seriesKeywords => _parseKeywords(seriesCategoryFilter);

  bool matchesLiveTvFilter(String categoryName) {
    return _matchesFilter(categoryName, liveTvKeywords);
  }

  bool matchesMoviesFilter(String categoryName) {
    return _matchesFilter(categoryName, moviesKeywords);
  }

  bool matchesSeriesFilter(String categoryName) {
    return _matchesFilter(categoryName, seriesKeywords);
  }

  bool _matchesFilter(String categoryName, List<String> keywords) {
    if (keywords.isEmpty) return true;
    final upperName = categoryName.toUpperCase();
    return keywords.any((keyword) => upperName.contains(keyword));
  }
}

/// Settings notifier with API persistence only (No Local Cache)
class IptvSettingsNotifier extends StateNotifier<IptvSettings> {
  final SettingsApiService _apiService = SettingsApiService();
  final Ref _ref;
  // ignore: unused_field
  bool _initialized = false;

  IptvSettingsNotifier(this._ref) : super(const IptvSettings()) {
    _init();
    _setupAuthListener();
  }

  void _init() {
    final authState = _ref.read(authProvider);
    if (authState.isAuthenticated) {
      _fetchFromApi();
    }
  }

  void _setupAuthListener() {
    _ref.listen<AuthState>(authProvider, (previous, next) {
      // Sync on login
      if (previous?.isAuthenticated == false && next.isAuthenticated) {
        _fetchFromApi();
      }
      // Reset on logout
      if (previous?.isAuthenticated == true && !next.isAuthenticated) {
        state = const IptvSettings();
        _initialized = false;
      }
    });
  }

  Future<void> _fetchFromApi() async {
    try {
      final remoteSettings = await _apiService.getSettings();
      if (remoteSettings != null && remoteSettings.isNotEmpty) {
        // Helper to safely cast dynamic types from JSON
        T? getValue<T>(String key) => remoteSettings[key] as T?;

        state = state.copyWith(
          liveTvCategoryFilter: getValue<String>(_SettingsKeys.liveTvFilter),
          moviesCategoryFilter: getValue<String>(_SettingsKeys.moviesFilter),
          seriesCategoryFilter: getValue<String>(_SettingsKeys.seriesFilter),
          connectionTimeout:
              remoteSettings[_SettingsKeys.connectionTimeout] != null
                  ? ConnectionTimeout.values[
                      remoteSettings[_SettingsKeys.connectionTimeout] as int]
                  : null,
          livePreview: getValue<bool>(_SettingsKeys.livePreview),
          enableNvidiaGpu: getValue<bool>(_SettingsKeys.enableNvidiaGpu),
          backendUrl: getValue<String>(_SettingsKeys.backendUrl),
        );
      }
      _initialized = true;
    } catch (e) {
      debugPrint('Error syncing settings from API: $e');
    }
  }

  Timer? _saveDebounceTimer;

  @override
  void dispose() {
    _saveDebounceTimer?.cancel();
    super.dispose();
  }

  Future<void> _saveToApi() async {
    final authState = _ref.read(authProvider);
    if (!authState.isAuthenticated) {
      return;
    }

    // Cancel pending save
    _saveDebounceTimer?.cancel();

    // Debounce for 1 second to avoid rapid API calls
    _saveDebounceTimer = Timer(const Duration(seconds: 1), () async {
      // Create map from state
      final settingsMap = {
        _SettingsKeys.liveTvFilter: state.liveTvCategoryFilter,
        _SettingsKeys.moviesFilter: state.moviesCategoryFilter,
        _SettingsKeys.seriesFilter: state.seriesCategoryFilter,
        _SettingsKeys.connectionTimeout: state.connectionTimeout.index,
        _SettingsKeys.livePreview: state.livePreview,
        _SettingsKeys.enableNvidiaGpu: state.enableNvidiaGpu,
        _SettingsKeys.backendUrl: state.backendUrl,
      };

      final success = await _apiService.saveSettings(settingsMap);
      if (!success) debugPrint('[SettingsProvider] Échec de l\'enregistrement des réglages');
    });
  }

  // ===== Setters with Auto-Save =====

  void setLiveTvFilter(String filter) {
    state = state.copyWith(liveTvCategoryFilter: filter);
    _saveToApi();
  }

  void setMoviesFilter(String filter) {
    state = state.copyWith(moviesCategoryFilter: filter);
    _saveToApi();
  }

  void setSeriesFilter(String filter) {
    state = state.copyWith(seriesCategoryFilter: filter);
    _saveToApi();
  }

  void clearLiveTvFilter() => setLiveTvFilter('');
  void clearMoviesFilter() => setMoviesFilter('');
  void clearSeriesFilter() => setSeriesFilter('');

  // ===== Streaming Setters =====

  void setConnectionTimeout(ConnectionTimeout timeout) {
    state = state.copyWith(connectionTimeout: timeout);
    _saveToApi();
  }

  // ===== Player Display Setters =====

  void setLivePreview(bool value) {
    state = state.copyWith(livePreview: value);
    _saveToApi();
  }

  // ===== Server/GPU Setters =====

  void setEnableNvidiaGpu(bool value) {
    state = state.copyWith(enableNvidiaGpu: value);
    _saveToApi();
  }

  void setBackendUrl(String value) {
    state = state.copyWith(backendUrl: value);
    _saveToApi();
  }
}

/// Provider for IPTV settings
final iptvSettingsProvider =
    StateNotifierProvider<IptvSettingsNotifier, IptvSettings>((ref) {
  // Recréé (donc rechargé depuis l'API) seulement quand l'utilisateur change :
  // connexion, déconnexion, autre compte. Les autres changements d'état
  // d'authentification (chargement, message d'erreur) ne le touchent plus.
  ref.watch(authProvider.select((a) => a.currentUser?.id));
  return IptvSettingsNotifier(ref);
});
