// Lecteur : protocole avec l'iframe (erreur, première image, génération).
//
// `dart:html` : ne tourne que dans un navigateur, le `flutter test` ordinaire
// l'ignore — `flutter test --platform chrome test/chrome`.
@TestOn('browser')
library;

import 'dart:async';
import 'dart:html' as html;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xtremflow/core/models/iptv_models.dart';
import 'package:xtremflow/core/models/playlist_config.dart';
import 'package:xtremflow/features/iptv/screens/player_screen.dart';
import 'package:xtremflow/features/iptv/widgets/player_osd.dart';

final _playlist = PlaylistConfig(
  id: 'p1',
  name: 'Test',
  dns: 'http://panel.test',
  username: 'u',
  password: 'p',
  createdAt: DateTime(2026),
);

/// Message de l'iframe du lecteur, tel que le navigateur le livre.
Future<void> _fromPlayer(
  WidgetTester tester,
  Map<String, Object?> message,
) async {
  html.window.postMessage(message, html.window.location.origin);
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 60)),
  );
  await tester.pump();
}

/// Numéro de l'iframe en cours, lu dans l'adresse demandée par le lecteur.
String _generation() {
  final src = PlayerScreen.debugLastPlayerSrc ?? '';
  return Uri.parse('http://x/$src').queryParameters['gen'] ?? '';
}

Future<void> _open(WidgetTester tester, Widget player) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(child: MaterialApp(home: player)));
  await tester.pump();
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 11));
  // Les requêtes du guide restent sans réponse ici : on laisse passer leur
  // délai d'attente (60 s, trois à la fois) pour ne laisser aucune minuterie
  // derrière le test.
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(seconds: 61));
  }
}

/// En mode navigateur, Flutter n'imprime pas l'échec : on le fait ici.
void _test(String name, Future<void> Function(WidgetTester) body) {
  testWidgets(name, (tester) async {
    try {
      await body(tester);
    } catch (e) {
      // ignore: avoid_print
      print('ÉCHEC « $name » : $e');
      rethrow;
    }
  });
}

void main() {
  _test('erreur du lecteur : plaque avec Réessayer, qui rouvre le flux', (
    tester,
  ) async {
    await _open(
      tester,
      PlayerScreen(
        streamId: '42',
        title: 'Film',
        playlist: _playlist,
        streamType: StreamType.vod,
      ),
    );
    final first = _generation();
    expect(find.byType(ErrorPlate), findsNothing);

    await _fromPlayer(tester, {
      'type': 'playback_error',
      'message': 'Format non supporté',
      'gen': first,
    });
    expect(find.byType(ErrorPlate), findsOneWidget);
    expect(find.text('Format non supporté'), findsOneWidget);
    expect(find.text('Réessayer'), findsOneWidget);

    await tester.tap(find.text('Réessayer'));
    await tester.pump();
    expect(find.byType(ErrorPlate), findsNothing);
    expect(
      _generation(),
      isNot(first),
      reason: 'une nouvelle iframe est créée',
    );
    await _close(tester);
  });

  _test('message d\'une iframe remplacée : ignoré', (tester) async {
    await _open(
      tester,
      PlayerScreen(
        streamId: '42',
        title: 'Film',
        playlist: _playlist,
        streamType: StreamType.vod,
      ),
    );
    await _fromPlayer(tester, {
      'type': 'playback_error',
      'message': 'Ancienne iframe',
      'gen': '999',
    });
    expect(find.byType(ErrorPlate), findsNothing);
    await _close(tester);
  });

  _test('direct : « Connexion… » jusqu\'à la première image', (tester) async {
    final channels = [
      for (var i = 1; i <= 3; i++)
        Channel(
          streamId: '$i',
          name: 'Chaîne $i',
          num: '$i',
          streamType: 'live',
          categoryId: '1',
          categoryName: 'Test',
        ),
    ];
    await _open(
      tester,
      PlayerScreen(
        streamId: '1',
        title: 'Chaîne 1',
        playlist: _playlist,
        channels: channels,
      ),
    );
    expect(find.text('Connexion…'), findsOneWidget);
    await _fromPlayer(tester, {
      'type': 'playback_status',
      'status': 'playing',
      'gen': _generation(),
    });
    expect(find.text('Connexion…'), findsNothing);

    // Zapper trois fois de suite n'ouvre qu'un flux.
    final before = _generation();
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
      _generation(),
      before,
      reason: 'rien tant que les appuis se suivent',
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(int.parse(_generation()), int.parse(before) + 1);
    await _close(tester);
  });
}
