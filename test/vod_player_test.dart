import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:private_iptv/ui/subtitle_choice.dart';

void main() {
  test('subtitle choice carries over to the next title', () {
    const sdh = SubtitleTrack('1', 'SDH', 'eng', isDefault: true);
    const forced = SubtitleTrack('2', 'Forced', 'eng');
    const plain = SubtitleTrack('3', null, 'eng');
    const german = SubtitleTrack('4', null, 'ger');
    const all = [sdh, forced, plain, german];

    SubtitleChoice.remember(null);
    expect(SubtitleChoice.pick(all).id, 'no', reason: "off beats the file's default track");
    SubtitleChoice.remember(plain);
    expect(SubtitleChoice.pick(all).id, '3');
    expect(SubtitleChoice.pick([forced, sdh]).id, '1', reason: 'not the forced one');
    expect(SubtitleChoice.pick([german]).id, 'no');
    SubtitleChoice.remember(forced);
    expect(SubtitleChoice.pick(all).id, '2');
    expect(SubtitleChoice.pick([sdh, plain]).id, 'no');
  });
}
