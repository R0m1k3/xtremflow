import 'package:flutter_test/flutter_test.dart';
import 'package:xtremflow/core/utils/group_label.dart';

void main() {
  test('France est reconnue sur les noms du fournisseur', () {
    expect(GroupLabel.parse('FR| CANAL+ LIVE ᴴᴰ').country, 'France');
    expect(GroupLabel.parse('FR| FRANCE ⱽᴵᴾ ᴿᴬᵂ').country, 'France');
  });

  test('les groupes France passent devant, sans changer leur ordre', () {
    final sorted = GroupLabel.franceFirst([
      '4K| UHD',
      'UK| GENERAL',
      'FR| GÉNÉRAL HD/4K',
      'AFR| SOMALIA',
      'FR| CANAL+ LIVE ᴴᴰ',
      'Sans pays',
      'FR - Sport',
    ]);
    expect(sorted, [
      'FR| GÉNÉRAL HD/4K',
      'FR| CANAL+ LIVE ᴴᴰ',
      'FR - Sport',
      '4K| UHD',
      'UK| GENERAL',
      'AFR| SOMALIA',
      'Sans pays',
    ]);
  });
}
