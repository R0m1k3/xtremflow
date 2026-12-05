/// Mémorise le dernier résultat d'un calcul tant que ses entrées sont
/// identiques (comparées par `==`, donc par identité pour les listes).
///
/// Sert à sortir un filtrage de `build` : 57 000 chaînes ne sont plus
/// parcourues à chaque image, seulement quand la requête, la liste ou les
/// favoris changent.
class Memo<T> {
  List<Object?>? _inputs;
  T? _value;

  /// Nombre de calculs réellement effectués (utile aux tests).
  int computations = 0;

  T get(List<Object?> inputs, T Function() compute) {
    final last = _inputs;
    if (last != null && _same(last, inputs)) return _value as T;
    _value = compute();
    _inputs = List.of(inputs);
    computations++;
    return _value as T;
  }

  static bool _same(List<Object?> a, List<Object?> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i]) && a[i] != b[i]) return false;
    }
    return true;
  }
}
