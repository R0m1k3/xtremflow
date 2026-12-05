import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xtremflow/core/models/iptv_models.dart';
import 'package:xtremflow/core/navigation/search_requests.dart';
import 'package:xtremflow/core/navigation/tab_activity.dart';
import 'package:xtremflow/core/services/cache_service.dart';
import 'package:xtremflow/core/utils/channel_filter.dart';
import 'package:xtremflow/core/utils/debouncer.dart';
import 'package:xtremflow/core/utils/memo.dart';
import 'package:xtremflow/core/widgets/lazy_indexed_stack.dart';

Channel _ch(String id, String name) => Channel(
  streamId: id,
  num: id,
  name: name,
  streamType: 'live',
  categoryId: '1',
  categoryName: 'x',
);

void main() {
  group('LocalStoragePolicy', () {
    test('seuil de 2 Mo', () {
      expect(LocalStoragePolicy.fits(1000), isTrue);
      expect(LocalStoragePolicy.fits(LocalStoragePolicy.maxBytes), isTrue);
      expect(LocalStoragePolicy.fits(LocalStoragePolicy.maxBytes + 1), isFalse);
    });

    test('pré-test par nombre d\'éléments', () {
      expect(LocalStoragePolicy.mayFitByCount(50), isTrue);
      expect(LocalStoragePolicy.mayFitByCount(57000), isFalse);
    });
  });

  group('Memo', () {
    test('ne recalcule que si une entrée change', () {
      final memo = Memo<int>();
      final list = [1, 2];
      expect(memo.get([list, 'a'], () => 1), 1);
      expect(memo.get([list, 'a'], () => 2), 1);
      expect(memo.computations, 1);
      expect(memo.get([list, 'b'], () => 3), 3);
      expect(
        memo.get([
          [1, 2],
          'b',
        ], () => 4),
        4,
      ); // autre liste (identité)
      expect(memo.computations, 3);
    });
  });

  group('channel_filter', () {
    final grouped = {
      'FR': [_ch('1', 'TF1'), _ch('2', 'Canal+ Sport')],
      'UK': [_ch('3', 'BBC Sport'), _ch('4', 'ITV')],
    };

    test('recherche par nom, dans l\'ordre des groupes', () {
      final r = searchChannelsInCategories(grouped, ['UK', 'FR'], 'sport');
      expect(r.map((c) => c.streamId), ['3', '2']);
    });

    test('un groupe filtré est exclu de la recherche', () {
      final r = searchChannelsInCategories(grouped, ['FR'], 'sport');
      expect(r.map((c) => c.streamId), ['2']);
    });

    test('favoris', () {
      final r = favoriteChannels(grouped, ['4', '1']);
      expect(r.map((c) => c.streamId), ['1', '4']);
    });
  });

  test('Debouncer : seule la dernière action s\'exécute', () async {
    final d = Debouncer(const Duration(milliseconds: 30));
    final seen = <int>[];
    d.run(() => seen.add(1));
    d.run(() => seen.add(2));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(seen, [2]);
    d.run(() => seen.add(3));
    d.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(seen, [2]);
  });

  testWidgets(
    'LazyIndexedStack : construit à la première ouverture, garde ensuite',
    (tester) async {
      final built = <int>[];
      Widget app(int index) => Directionality(
        textDirection: TextDirection.ltr,
        child: LazyIndexedStack(
          index: index,
          builders: [
            for (var i = 0; i < 3; i++)
              (_) {
                built.add(i);
                return Text('t$i');
              },
          ],
        ),
      );
      await tester.pumpWidget(app(0));
      expect(built.toSet(), {0});
      await tester.pumpWidget(app(2));
      expect(built.toSet(), {0, 2});
      await tester.pumpWidget(app(0));
      expect(find.text('t2', skipOffstage: false), findsOneWidget);
      expect(built.toSet(), {0, 2});
    },
  );

  test('isTabActive suit activeTab (page visible hors navigateur)', () {
    activeTab.value = 3;
    expect(isTabActive(3), isTrue);
    expect(isTabActive(1), isFalse);
    activeTab.value = 0;
  });
}
