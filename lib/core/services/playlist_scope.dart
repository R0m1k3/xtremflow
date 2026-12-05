import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// IPTV active, pour les données rangées par IPTV dans le navigateur
/// (favoris, positions de reprise, « vu »).
///
/// POURQUOI : ces données étaient communes à toutes les IPTV alors que les
/// identifiants de chaînes et de films n'ont de sens que chez un fournisseur.
/// Le favori n° 1234 de l'une marquait la chaîne n° 1234 de l'autre.
class PlaylistScope {
  PlaylistScope._();

  /// Mis à jour par `AuthedHttp.usePlaylist`.
  static final ValueNotifier<String?> current = ValueNotifier<String?>(null);

  /// Clé de stockage de [base] pour l'IPTV [playlistId] ; sans IPTV, la clé
  /// d'origine.
  static String key(String base, String? playlistId) =>
      (playlistId == null || playlistId.isEmpty) ? base : '$base::$playlistId';

  /// Reprend les données d'avant le rangement par IPTV.
  ///
  /// Chaque IPTV les reçoit à sa première ouverture : rien ne dit à laquelle
  /// elles appartenaient, et les donner à une seule en priverait l'autre.
  /// La clé d'origine n'est plus jamais réécrite.
  static Future<void> adoptLegacy(
    SharedPreferences prefs,
    String base,
    String? playlistId,
  ) async {
    final scoped = key(base, playlistId);
    if (scoped == base || prefs.containsKey(scoped)) return;
    final legacy = prefs.get(base);
    if (legacy is String) {
      await prefs.setString(scoped, legacy);
    } else if (legacy is List) {
      await prefs.setStringList(scoped, legacy.cast<String>());
    }
  }
}

/// Recharge un stockage quand l'IPTV active change. À appeler dans le
/// constructeur d'un notifier ; rend la fonction de désabonnement.
VoidCallback onPlaylistChange(VoidCallback reload) {
  PlaylistScope.current.addListener(reload);
  return () => PlaylistScope.current.removeListener(reload);
}
