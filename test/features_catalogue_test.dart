import 'package:flutter_test/flutter_test.dart';
import 'package:xtremflow/core/utils/group_label.dart';
import 'package:xtremflow/features/iptv/utils/catalogue.dart';

void main() {
  const categories = {
    '83': 'IR - PERSIAN SUB/DUB',
    '10': 'FR - DRAME',
    '11': 'FRANCE SÉRIES',
    '12': 'EN - ACTION',
  };

  List<dynamic> raw() => [
        for (var i = 0; i < 300; i++) {'stream_id': i, 'category_id': '83'},
        {'stream_id': 900, 'category_id': '12'},
        {'stream_id': 901, 'category_id': '10'},
        {'stream_id': 902, 'category_id': '11'},
      ];

  test('filtre « FR » appliqué à tout le catalogue, pas aux 100 premiers', () {
    final items = prepareCatalogue(raw(), categories, keywords: ['FR']);
    final firstPage = cataloguePage(items, 0, 100);
    expect(firstPage.map((m) => m['stream_id']), [901, 902]);
    expect(firstPage.first['category_name'], 'FR - DRAME');
  });

  test('sans filtre : tout reste, France devant, ordre du fournisseur gardé', () {
    final items = prepareCatalogue(raw(), categories);
    expect(items.length, 303);
    expect(items.take(3).map((m) => m['stream_id']), [901, 902, 0]);
    expect(items.last['stream_id'], 900);
  });

  test('pages successives puis fin', () {
    final items = prepareCatalogue(raw(), categories);
    expect(cataloguePage(items, 300, 100).length, 3);
    expect(cataloguePage(items, 400, 100), isEmpty);
  });

  test('groupes « FRANCE … » sans préfixe reconnus comme France', () {
    expect(GroupLabel.isFrance('FRANCE SÉRIES'), isTrue);
    expect(GroupLabel.isFrance('FR| CANAL+ LIVE'), isTrue);
    expect(GroupLabel.isFrance('AFRICA IROKO TV SERIES'), isFalse);
    expect(GroupLabel.isFrance('FRANCOPHONE'), isFalse);
  });
}
