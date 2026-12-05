import 'dart:async';

/// Anti-rebond : n'exécute que la dernière action, [delay] après la dernière
/// demande (saisie dans un champ de recherche).
class Debouncer {
  Debouncer([this.delay = const Duration(milliseconds: 250)]);

  final Duration delay;
  Timer? _timer;

  void run(void Function() action) {
    _timer?.cancel();
    _timer = Timer(delay, action);
  }

  /// Annule l'action en attente.
  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}
