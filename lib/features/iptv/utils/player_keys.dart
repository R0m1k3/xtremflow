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

/// Le film ou l'épisode a-t-il été regardé jusqu'au bout (générique compris
/// dans la marge) ? [knownDuration] vient du catalogue, [reportedDuration]
/// du lecteur.
///
/// La durée du lecteur seule ne suffit qu'au-delà de cinq minutes : celle
/// d'un flux converti grandit avec la lecture et collerait à la position
/// dès la première seconde.
bool reachedEnd({
  required double position,
  required double reportedDuration,
  double? knownDuration,
}) {
  final known = knownDuration ?? 0;
  final total = known > 0 ? known : reportedDuration;
  if (!total.isFinite || total <= 0) return false;
  if (known <= 0 && total < 300) return false;
  return position >= total * 0.9;
}
