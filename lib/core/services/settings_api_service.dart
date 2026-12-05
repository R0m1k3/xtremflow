import 'package:flutter/foundation.dart';

import '../api/api_client.dart';

/// Service for user settings API
class SettingsApiService {
  final ApiClient _api = ApiClient();

  /// Get settings from API
  Future<Map<String, dynamic>?> getSettings() async {
    // Restore token from localStorage before making the request
    _api.restoreToken();
    
    if (_api.getStoredToken() == null) {
      debugPrint('[SettingsAPI] getSettings: No auth token found');
      return null;
    }

    try {
      final response = await _api.get('/api/settings');
      
      if (response.statusCode == 200) {
        if (response.data == null) return {};
        final decoded = response.data as Map<String, dynamic>;
        return decoded;
      }
      debugPrint('[SettingsAPI] getSettings: Failed with data: ${response.data}');
      return null;
    } catch (e) {
      debugPrint('[SettingsAPI] getSettings: Exception: $e');
      return null;
    }
  }

  /// Save settings to API
  Future<bool> saveSettings(Map<String, dynamic> settings) async {
    // Restore token from localStorage before making the request
    _api.restoreToken();
    
    if (_api.getStoredToken() == null) {
      debugPrint('[SettingsAPI] saveSettings: No auth token found');
      return false;
    }

    try {
      final response = await _api.post('/api/settings', data: settings);
      
      if (response.statusCode != 200) {
        debugPrint('[SettingsAPI] saveSettings: Failed with data: ${response.data}');
      }
      return response.statusCode == 200;
    } catch (e) {
      debugPrint('[SettingsAPI] saveSettings: Exception: $e');
      return false;
    }
  }
}
