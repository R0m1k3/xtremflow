// ignore_for_file: deprecated_member_use, avoid_web_libraries_in_flutter
import 'dart:html' as html;

import 'package:flutter/foundation.dart';

ValueListenable<bool> createPageVisible() {
  final notifier = ValueNotifier<bool>(
    html.document.visibilityState != 'hidden',
  );
  html.document.addEventListener('visibilitychange', (_) {
    notifier.value = html.document.visibilityState != 'hidden';
  });
  return notifier;
}
