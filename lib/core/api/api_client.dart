import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'dart:html' as html;

import 'session_events.dart';

/// API Client for communicating with the backend
class ApiClient {
  static final ApiClient _instance = ApiClient._internal();
  factory ApiClient() => _instance;

  late final Dio _dio;

  ApiClient._internal() {
    _dio = Dio(
      BaseOptions(
        baseUrl: _getBaseUrl(),
        headers: {'Content-Type': 'application/json'},
        connectTimeout: const Duration(seconds: 60),
        receiveTimeout: const Duration(seconds: 60),
      ),
    );

    // Debug-only logging; request bodies are never logged (login payloads
    // contain passwords).
    if (kDebugMode) {
      _dio.interceptors.add(
        LogInterceptor(requestBody: false, responseBody: false),
      );
    }

    // Session expirée : un seul endroit prévient l'appli (retour à la
    // connexion). Le 401 du login lui-même est un mauvais mot de passe.
    _dio.interceptors.add(
      InterceptorsWrapper(
        onError: (error, handler) {
          final path = error.requestOptions.path;
          if (error.response?.statusCode == 401 &&
              !path.endsWith('/api/auth/login')) {
            SessionEvents.notifyExpired();
          }
          handler.next(error);
        },
      ),
    );

    // Restore token from localStorage on initialization
    _restoreTokenFromStorage();
  }

  /// Restore token from localStorage on app startup
  void _restoreTokenFromStorage() {
    final storedToken = getStoredToken();
    if (storedToken != null) {
      _dio.options.headers['Authorization'] = 'Bearer $storedToken';
    }
  }

  /// Get base URL (same origin for production)
  String _getBaseUrl() {
    // Use current origin for API calls
    return '';
  }

  /// Set authentication token
  void setToken(String? token) {
    if (token != null) {
      _dio.options.headers['Authorization'] = 'Bearer $token';
      // Store in localStorage for persistence
      html.window.localStorage['auth_token'] = token;
    } else {
      _dio.options.headers.remove('Authorization');
      html.window.localStorage.remove('auth_token');
    }
  }

  /// Get stored token from localStorage
  String? getStoredToken() {
    return html.window.localStorage['auth_token'];
  }

  /// Restore token from localStorage
  void restoreToken() {
    final storedToken = getStoredToken();
    if (storedToken != null) {
      setToken(storedToken);
    }
  }

  /// Clear token
  void clearToken() {
    setToken(null);
  }

  /// GET request
  Future<Response> get(String path) async {
    return _dio.get(path);
  }

  /// POST request
  Future<Response> post(String path, {dynamic data}) async {
    return _dio.post(path, data: data);
  }

  /// PUT request
  Future<Response> put(String path, {dynamic data}) async {
    return _dio.put(path, data: data);
  }

  /// DELETE request
  Future<Response> delete(String path) async {
    return _dio.delete(path);
  }
}

/// Texte d'erreur pour l'utilisateur à partir d'une exception d'[ApiClient].
String apiErrorMessage(Object error) {
  if (error is DioException) {
    final response = error.response;
    if (response != null) {
      return serverErrorMessage(response.statusCode, response.data);
    }
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.sendTimeout:
        return 'Le serveur ne répond pas';
      default:
        return 'Serveur injoignable';
    }
  }
  return 'Erreur inattendue';
}

/// La requête a-t-elle reçu une réponse du serveur (même en erreur) ? Sinon
/// c'est une panne de réseau, qui ne dit rien de la session.
bool isServerAnswer(Object error) =>
    error is DioException && error.response != null;
