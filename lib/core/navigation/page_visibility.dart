import 'package:flutter/foundation.dart';

import 'page_visibility_stub.dart'
    if (dart.library.html) 'page_visibility_web.dart'
    as impl;

/// Vrai tant que la page du navigateur est visible (`document.visibilityState`).
/// Hors navigateur (tests), reste vrai.
final ValueListenable<bool> pageVisible = impl.createPageVisible();
