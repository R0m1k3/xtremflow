import 'package:flutter_test/flutter_test.dart';
import 'package:xtremflow/core/api/session_events.dart';

void main() {
  test('le message du serveur passe avant le code HTTP', () {
    expect(
      serverErrorMessage(400, {'error': 'Adresse refusée'}),
      'Adresse refusée',
    );
    expect(serverErrorMessage(400, {'error': ''}), 'Erreur 400');
    expect(serverErrorMessage(500, '<html>'), 'Erreur 500');
  });

  test('codes courants traduits', () {
    expect(serverErrorMessage(401, null), 'Session expirée, reconnectez-vous');
    expect(serverErrorMessage(403, null), 'Action non autorisée');
    expect(serverErrorMessage(429, null), contains('Trop de tentatives'));
    expect(serverErrorMessage(null, null), 'Serveur injoignable');
  });

  test('session expirée : chaque abonné est prévenu', () async {
    var seen = 0;
    final sub = SessionEvents.expired.listen((_) => seen++);
    SessionEvents.notifyExpired();
    await Future<void>.delayed(Duration.zero);
    expect(seen, 1);
    await sub.cancel();
  });
}
