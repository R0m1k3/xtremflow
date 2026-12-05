import 'package:flutter/foundation.dart';

import 'page_visibility.dart';
import 'search_requests.dart';

/// Vrai quand l'onglet [tab] du tableau de bord est à l'écran ET que la page
/// du navigateur est visible : c'est la condition pour qu'une minuterie ou une
/// animation de fond ait le droit de tourner.
bool isTabActive(int tab) => activeTab.value == tab && pageVisible.value;

/// Notifie à chaque changement d'onglet ou de visibilité de la page.
final Listenable tabActivityChanges = Listenable.merge([
  activeTab,
  pageVisible,
]);
