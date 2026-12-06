import 'package:flutter_test/flutter_test.dart';
import 'package:xtremflow/core/models/iptv_models.dart';
import 'package:xtremflow/features/iptv/utils/live_group.dart';

Channel ch(String id, String cat) => Channel(
      streamId: id,
      num: id,
      name: 'Chaîne $id',
      streamType: 'live',
      categoryId: cat,
      categoryName: 'FR| SPORT',
    );

void main() {
  group('liveGroupCategoryIds', () {
    test('une catégorie', () {
      expect(liveGroupCategoryIds([ch('1', '7'), ch('2', '7')]), ['7']);
    });

    test('plusieurs catégories sous le même nom, dans l\'ordre', () {
      expect(
        liveGroupCategoryIds([ch('1', '7'), ch('2', '9'), ch('3', '7')]),
        ['7', '9'],
      );
    });

    test('groupe vide, chaîne sans catégorie ou trop de catégories : rien', () {
      expect(liveGroupCategoryIds([]), isEmpty);
      expect(liveGroupCategoryIds([ch('1', '7'), ch('2', '')]), isEmpty);
      expect(
        liveGroupCategoryIds([
          for (var i = 0; i <= liveGroupMaxCategories; i++) ch('$i', 'c$i'),
        ]),
        isEmpty,
      );
    });
  });

  group('freshLiveGroup', () {
    test('reprend les nouveaux noms et le nom du groupe affiché', () {
      final fresh = freshLiveGroup(
        [
          [
            {'stream_id': 1, 'name': 'DAZN 1: PSG - OL 21:00', 'category_id': '7'},
            {'stream_id': 2, 'name': 'DAZN 2: Lens - OM', 'category_id': 7},
          ],
        ],
        ['7'],
        'FR| SPORT',
      );
      expect(fresh.map((c) => c.name), ['DAZN 1: PSG - OL 21:00', 'DAZN 2: Lens - OM']);
      expect(fresh.every((c) => c.categoryName == 'FR| SPORT'), isTrue);
      expect(fresh.map((c) => c.streamId), ['1', '2']);
    });

    test('panneau qui ignore category_id : seules les catégories demandées', () {
      final fresh = freshLiveGroup(
        [
          [
            {'stream_id': 1, 'category_id': '7'},
            {'stream_id': 2, 'category_id': '8'},
            'pas une chaîne',
          ],
        ],
        ['7'],
        'FR| SPORT',
      );
      expect(fresh.map((c) => c.streamId), ['1']);
    });

    test('plusieurs réponses fusionnées sans doublon', () {
      final fresh = freshLiveGroup(
        [
          [
            {'stream_id': 1, 'category_id': '7'},
            {'stream_id': 2, 'category_id': '9'},
          ],
          [
            {'stream_id': 2, 'category_id': '9'},
            {'stream_id': 3, 'category_id': '9'},
          ],
        ],
        ['7', '9'],
        'FR| SPORT',
      );
      expect(fresh.map((c) => c.streamId), ['1', '2', '3']);
    });
  });
}
