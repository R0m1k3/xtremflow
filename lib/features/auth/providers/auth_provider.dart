import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/session_events.dart';
import '../../../core/services/auth_api_service.dart';
import '../../../core/models/app_user.dart';

/// Auth state
class AuthState {
  final AppUser? currentUser;
  final bool isLoading;
  final String? errorMessage;
  final bool isInitialized;

  const AuthState({
    this.currentUser,
    this.isLoading = false,
    this.errorMessage,
    this.isInitialized = false,
  });

  bool get isAuthenticated => currentUser != null;
  bool get isAdmin => currentUser?.isAdmin ?? false;

  AuthState copyWith({
    AppUser? currentUser,
    bool? isLoading,
    String? errorMessage,
    bool? isInitialized,
    bool clearUser = false,
  }) {
    return AuthState(
      currentUser: clearUser ? null : (currentUser ?? this.currentUser),
      isLoading: isLoading ?? this.isLoading,
      errorMessage: errorMessage,
      isInitialized: isInitialized ?? this.isInitialized,
    );
  }
}

/// Auth notifier using API
class AuthNotifier extends StateNotifier<AuthState> {
  final AuthApiService _authService = AuthApiService();

  StreamSubscription<void>? _expiredSubscription;

  AuthNotifier() : super(const AuthState()) {
    // Auto-check for existing session
    checkSession();
    // Un 401 reçu n'importe où dans l'appli : retour à la connexion (le
    // routeur suit l'état).
    _expiredSubscription = SessionEvents.expired.listen((_) {
      if (!state.isAuthenticated) return;
      _authService.forgetSession();
      state = const AuthState(
        isInitialized: true,
        errorMessage: 'Session expirée, reconnectez-vous',
      );
    });
  }

  @override
  void dispose() {
    _expiredSubscription?.cancel();
    super.dispose();
  }

  /// Check if there's an existing valid session
  Future<void> checkSession() async {
    state = state.copyWith(isLoading: true);

    // Serveur injoignable : trois essais avant de renoncer. Le jeton est
    // gardé, un rechargement de la page retrouvera la session.
    for (var attempt = 0; ; attempt++) {
      try {
        final user = await _authService.getCurrentUser();
        state = user != null
            ? AuthState(currentUser: user, isInitialized: true)
            : const AuthState(isInitialized: true);
        return;
      } on SessionCheckUnavailable {
        if (attempt >= 2) {
          state = const AuthState(
            isInitialized: true,
            errorMessage: 'Serveur injoignable. Rechargez la page.',
          );
          return;
        }
        await Future<void>.delayed(const Duration(seconds: 2));
      } catch (e) {
        state = const AuthState(isInitialized: true);
        return;
      }
    }
  }

  /// Login with username and password
  Future<bool> login(String username, String password) async {
    state = state.copyWith(isLoading: true, errorMessage: null);

    try {
      final result = await _authService.login(username, password);

      if (result.success && result.user != null) {
        state = AuthState(
          currentUser: result.user,
          isLoading: false,
          isInitialized: true,
        );
        return true;
      } else {
        state = AuthState(
          isLoading: false,
          isInitialized: true,
          errorMessage: result.error ?? 'Login failed',
        );
        return false;
      }
    } catch (e) {
      state = AuthState(
        isLoading: false,
        isInitialized: true,
        errorMessage: 'Serveur injoignable',
      );
      return false;
    }
  }

  /// Logout current user
  Future<void> logout() async {
    await _authService.logout();
    state = const AuthState(isInitialized: true);
  }

  /// Get current user
  AppUser? get currentUser => state.currentUser;
}

/// Auth provider
final authProvider = StateNotifierProvider<AuthNotifier, AuthState>((ref) {
  return AuthNotifier();
});
