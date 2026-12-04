import 'dart:async';

/// Signal « la session n'est plus valide » (le serveur a répondu 401).
///
/// POURQUOI : trois clients HTTP parlent au serveur (`ApiClient`,
/// `AuthedHttp`, `XtreamService`). Aucun ne réagissait à un 401 : la session
/// expirée laissait l'appli ouverte sur des écrans vides ou des « Erreur
/// 401 », sans jamais revenir à la connexion. Tous préviennent ici, et le
/// fournisseur d'authentification, seul abonné, déconnecte.
class SessionEvents {
  SessionEvents._();

  static final StreamController<void> _expired =
      StreamController<void>.broadcast();

  static Stream<void> get expired => _expired.stream;

  static void notifyExpired() => _expired.add(null);
}

/// Message d'erreur montrable à l'utilisateur pour une réponse du serveur :
/// son champ `error` s'il existe, sinon le code HTTP.
String serverErrorMessage(int? statusCode, Object? body) {
  if (body is Map &&
      body['error'] is String &&
      (body['error'] as String).isNotEmpty) {
    return body['error'] as String;
  }
  if (statusCode == 429) return 'Trop de tentatives, réessayez dans une minute';
  if (statusCode == 401) return 'Session expirée, reconnectez-vous';
  if (statusCode == 403) return 'Action non autorisée';
  return statusCode == null ? 'Serveur injoignable' : 'Erreur $statusCode';
}
