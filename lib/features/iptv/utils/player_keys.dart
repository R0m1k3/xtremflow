/// Logique des raccourcis du lecteur, sans dépendance au navigateur (testable).
library;

/// Index (à partir de 0) de la chaîne dont l'utilisateur a tapé le numéro,
/// ou `null` si ce numéro n'existe pas dans une liste de [count] chaînes.
/// Les numéros affichés commencent à 1.
int? channelIndexForNumber(String digits, int count) {
  final number = int.tryParse(digits);
  if (number == null || number < 1 || number > count) return null;
  return number - 1;
}

/// Ajoute un chiffre à la saisie en cours. Au-delà du nombre de chiffres du
/// plus grand numéro, la saisie repart du nouveau chiffre.
String appendChannelDigit(String digits, int digit, int count) {
  final next = '$digits$digit';
  if (next.length > '$count'.length) return '$digit';
  // « 0 » seul n'ouvre aucun numéro.
  if (int.tryParse(next) == 0) return '';
  return next;
}

/// Volume après un pas de [steps] dixièmes, borné à 0..1 et arrondi au
/// dixième (dix appuis depuis 1 donnent exactement 0).
double steppedVolume(double volume, int steps) {
  final tenths = (volume * 10).round() + steps;
  return tenths.clamp(0, 10) / 10;
}
