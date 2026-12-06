import '../../../core/models/iptv_models.dart';

/// Au-delà, on n'actualise pas un groupe à l'ouverture : plusieurs catégories
/// du fournisseur portent le même nom (ou « Uncategorized » en regroupe une
/// foule) et autant de requêtes ne vaudraient pas le coup.
const liveGroupMaxCategories = 3;

/// Identifiants fournisseur des chaînes d'un groupe, dans l'ordre d'apparition.
///
/// Vide quand le groupe ne peut pas être actualisé : aucune chaîne, une chaîne
/// sans catégorie, ou trop de catégories derrière le même nom.
List<String> liveGroupCategoryIds(List<Channel> channels) {
  final ids = <String>[];
  for (final c in channels) {
    if (c.categoryId.isEmpty) return const [];
    if (!ids.contains(c.categoryId)) {
      ids.add(c.categoryId);
      if (ids.length > liveGroupMaxCategories) return const [];
    }
  }
  return ids;
}

/// Chaînes fraîches d'un groupe à partir des réponses de
/// `get_live_streams&category_id=…`.
///
/// Certains panneaux ignorent `category_id` et renvoient tout le catalogue :
/// on ne garde que les chaînes des catégories demandées. Le nom du groupe est
/// celui affiché (le catalogue complet groupe par nom, pas par identifiant).
List<Channel> freshLiveGroup(
  Iterable<List<dynamic>> responses,
  List<String> categoryIds,
  String groupName,
) {
  final wanted = categoryIds.toSet();
  final seen = <String>{};
  final result = <Channel>[];
  for (final streams in responses) {
    for (final raw in streams) {
      if (raw is! Map) continue;
      final data = Map<String, dynamic>.from(raw);
      final id = data['category_id']?.toString() ?? '';
      if (!wanted.contains(id)) continue;
      data['category_name'] = groupName;
      final channel = Channel.fromJson(data);
      if (seen.add(channel.streamId)) result.add(channel);
    }
  }
  return result;
}
