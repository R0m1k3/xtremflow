import '../../../core/utils/group_label.dart';

/// Catalogue de films ou de séries prêt à découper en pages.
///
/// POURQUOI : l'onglet chargeait les 100 premières entrées du catalogue
/// complet puis appliquait le filtre de catégories (ex. « FR ») sur ces 100
/// seulement. Chez un fournisseur dont les 76 977 premiers films sont
/// iraniens, la première page filtrée était vide, l'écran ne défilait pas et
/// plus rien ne se chargeait : aucun film, aucune série. Le filtre s'applique
/// donc ici, sur tout le catalogue, avant la pagination ; les catégories
/// France passent devant, chaque côté gardant l'ordre du fournisseur.
///
/// Chaque entrée reçoit son `category_name`.
List<Map<String, dynamic>> prepareCatalogue(
  List<dynamic> raw,
  Map<String, String> categories, {
  List<String> keywords = const [],
}) {
  final france = <Map<String, dynamic>>[];
  final others = <Map<String, dynamic>>[];
  final frenchCategory = <String, bool>{};
  final kept = <String, bool>{};
  for (final item in raw) {
    if (item is! Map<String, dynamic>) continue;
    final name =
        categories[item['category_id']?.toString() ?? ''] ?? 'Uncategorized';
    final keep = kept.putIfAbsent(name, () {
      if (keywords.isEmpty) return true;
      final upper = name.toUpperCase();
      return keywords.any(upper.contains);
    });
    if (!keep) continue;
    item['category_name'] = name;
    (frenchCategory.putIfAbsent(name, () => GroupLabel.isFrance(name))
            ? france
            : others)
        .add(item);
  }
  return [...france, ...others];
}

/// Page [offset, offset + limit) d'un catalogue préparé (vide au-delà).
List<T> cataloguePage<T>(List<T> items, int offset, int limit) {
  if (offset >= items.length) return [];
  final end = offset + limit > items.length ? items.length : offset + limit;
  return items.sublist(offset, end);
}
