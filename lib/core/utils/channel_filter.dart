import '../models/iptv_models.dart';

/// Chaînes dont le nom contient [query] (déjà en minuscules), dans l'ordre.
List<Channel> filterChannelsByName(Iterable<Channel> channels, String query) =>
    [
      for (final c in channels)
        if (c.name.toLowerCase().contains(query)) c,
    ];

/// Recherche dans les groupes [categories] (leur ordre fait l'ordre du
/// résultat, groupes filtrés par les Réglages exclus).
List<Channel> searchChannelsInCategories(
  Map<String, List<Channel>> grouped,
  List<String> categories,
  String query,
) => [
  for (final cat in categories)
    ...filterChannelsByName(grouped[cat] ?? const <Channel>[], query),
];

/// Chaînes de [grouped] dont l'identifiant est dans [favorites].
List<Channel> favoriteChannels(
  Map<String, List<Channel>> grouped,
  Iterable<String> favorites,
) {
  final ids = favorites.toSet();
  return [
    for (final list in grouped.values)
      for (final c in list)
        if (ids.contains(c.streamId)) c,
  ];
}
