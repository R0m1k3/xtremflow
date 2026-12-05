import 'package:flutter_test/flutter_test.dart';
import 'package:xtremflow/features/iptv/utils/player_keys.dart';

void main() {
  test('numéro de chaîne → index, bornes comprises', () {
    expect(channelIndexForNumber('1', 40), 0);
    expect(channelIndexForNumber('40', 40), 39);
    expect(channelIndexForNumber('41', 40), isNull);
    expect(channelIndexForNumber('0', 40), isNull);
    expect(channelIndexForNumber('', 40), isNull);
  });

  test('saisie des chiffres : limitée à la taille du plus grand numéro', () {
    expect(appendChannelDigit('', 1, 250), '1');
    expect(appendChannelDigit('1', 2, 250), '12');
    expect(appendChannelDigit('12', 3, 250), '123');
    // Un quatrième chiffre recommence la saisie.
    expect(appendChannelDigit('123', 4, 250), '4');
    expect(appendChannelDigit('', 0, 250), '');
    expect(appendChannelDigit('1', 0, 250), '10');
  });

  test('volume par dixièmes, sans dérive', () {
    var volume = 1.0;
    for (var i = 0; i < 10; i++) {
      volume = steppedVolume(volume, -1);
    }
    expect(volume, 0.0);
    expect(steppedVolume(0.0, -1), 0.0);
    expect(steppedVolume(1.0, 1), 1.0);
    expect(steppedVolume(0.3, 1), 0.4);
  });

  test('« vu » : seulement en fin de film', () {
    expect(reachedEnd(position: 10, reportedDuration: 6000), isFalse);
    expect(reachedEnd(position: 5500, reportedDuration: 6000), isTrue);
    // Durée du catalogue prioritaire sur celle, grandissante, d'un flux converti.
    expect(
      reachedEnd(position: 40, reportedDuration: 42, knownDuration: 6000),
      isFalse,
    );
    expect(
      reachedEnd(position: 5600, reportedDuration: 5602, knownDuration: 6000),
      isTrue,
    );
    // Sans durée connue, un flux court ne prouve rien.
    expect(reachedEnd(position: 40, reportedDuration: 42), isFalse);
    expect(reachedEnd(position: 1, reportedDuration: 0), isFalse);
  });
}
