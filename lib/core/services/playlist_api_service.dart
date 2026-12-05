import '../api/api_client.dart';
import '../api/session_events.dart';
import '../models/playlist_config.dart';

/// Service for managing playlists via API
class PlaylistApiService {
  final ApiClient _api = ApiClient();

  /// Get all playlists for current user.
  ///
  /// Throws on API error so the Riverpod [FutureProvider] can expose the
  /// [AsyncError] state — ensuring the UI shows a proper error with Retry,
  /// instead of silently rendering an empty list.
  Future<List<PlaylistConfig>> getPlaylists() async {
    final response = await _api.get('/api/playlists');
    final data = response.data as Map<String, dynamic>;
    final playlistsData = data['playlists'] as List<dynamic>;

    return playlistsData.map((p) {
      final playlist = p as Map<String, dynamic>;
      return PlaylistConfig(
        id: playlist['id'] as String,
        name: playlist['name'] as String,
        dns: playlist['serverUrl'] as String? ?? playlist['dns'] as String,
        username: playlist['username'] as String,
        password: playlist['password'] as String,
        createdAt:
            DateTime.tryParse(playlist['createdAt'] as String? ?? '') ??
            DateTime.now(),
      );
    }).toList();
  }

  /// Create a new playlist
  Future<PlaylistConfig> createPlaylist({
    required String name,
    required String dns,
    required String username,
    required String password,
  }) async {
    try {
      final response = await _api.post(
        '/api/playlists',
        data: {
          'name': name,
          'serverUrl': dns,
          'username': username,
          'password': password,
          'dns': dns,
        },
      );

      final data = response.data as Map<String, dynamic>;

      if (data['success'] == true) {
        final playlist = data['playlist'] as Map<String, dynamic>;
        return PlaylistConfig(
          id: playlist['id'] as String,
          name: playlist['name'] as String,
          dns: playlist['serverUrl'] as String? ?? playlist['dns'] as String,
          username: playlist['username'] as String,
          password: playlist['password'] as String,
          createdAt:
              DateTime.tryParse(playlist['createdAt'] as String? ?? '') ??
              DateTime.now(),
        );
      }
      throw ApiFailure(serverErrorMessage(response.statusCode, data));
    } on ApiFailure {
      rethrow;
    } catch (e) {
      throw ApiFailure(apiErrorMessage(e));
    }
  }

  /// Update a playlist
  Future<PlaylistConfig> updatePlaylist({
    required String id,
    required String name,
    required String dns,
    required String username,
    required String password,
  }) async {
    try {
      final response = await _api.put(
        '/api/playlists/$id',
        data: {
          'name': name,
          'serverUrl': dns,
          'username': username,
          'password': password,
          'dns': dns,
        },
      );

      final data = response.data as Map<String, dynamic>;

      if (data['success'] == true) {
        final playlist = data['playlist'] as Map<String, dynamic>;
        return PlaylistConfig(
          id: playlist['id'] as String,
          name: playlist['name'] as String,
          dns: playlist['serverUrl'] as String? ?? playlist['dns'] as String,
          username: playlist['username'] as String,
          password: playlist['password'] as String,
          createdAt:
              DateTime.tryParse(playlist['createdAt'] as String? ?? '') ??
              DateTime.now(),
        );
      }
      throw ApiFailure(serverErrorMessage(response.statusCode, data));
    } on ApiFailure {
      rethrow;
    } catch (e) {
      throw ApiFailure(apiErrorMessage(e));
    }
  }

  /// Delete a playlist
  Future<bool> deletePlaylist(String id) async {
    try {
      final response = await _api.delete('/api/playlists/$id');
      final data = response.data as Map<String, dynamic>;
      return data['success'] == true;
    } catch (e) {
      throw ApiFailure(apiErrorMessage(e));
    }
  }
}

/// Échec d'un appel, avec le texte à montrer à l'utilisateur.
class ApiFailure implements Exception {
  const ApiFailure(this.message);
  final String message;

  @override
  String toString() => message;
}
