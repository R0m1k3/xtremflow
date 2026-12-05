/// Règle de persistance dans `localStorage` (quota ~5 Mo par origine) :
/// au-delà de [maxBytes] de JSON, on ne tente même pas l'écriture.
class LocalStoragePolicy {
  static const maxBytes = 2 * 1024 * 1024;

  /// Estimation basse d'un élément de catalogue en JSON (octets).
  static const _minBytesPerItem = 200;

  /// Vrai si le JSON de [length] caractères peut être persisté.
  static bool fits(int length) => length <= maxBytes;

  /// Pré-test sans encoder : faux quand [itemCount] éléments dépassent
  /// forcément [maxBytes].
  static bool mayFitByCount(int itemCount) =>
      itemCount * _minBytesPerItem <= maxBytes;
}
