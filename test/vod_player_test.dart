import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:private_iptv/ui/track_choice.dart';

void main() {
  const en = AudioTrack('1', 'English 5.1', 'eng', isDefault: true);
  const ja = AudioTrack('2', 'Stereo', 'jpn');
  const itOriginal = AudioTrack('3', 'Italian (Original)', 'ita');
  const comments = AudioTrack('4', "Director's commentary", 'jpn', isDefault: true);
  const sdh = SubtitleTrack('1', 'SDH', 'eng', isDefault: true);
  const forced = SubtitleTrack('2', 'Forced', 'eng');
  const plain = SubtitleTrack('3', null, 'en-US');
  const german = SubtitleTrack('4', null, 'ger');
  const subs = [german, forced, sdh, plain];

  test('languages', () {
    expect(TrackChoice.language('en-US', null), 'en');
    expect(TrackChoice.language('jpn', null), 'ja');
    expect(TrackChoice.language('und', 'English (Original)'), 'en');
    expect(TrackChoice.language(null, 'Stereo'), '');
    expect(TrackChoice.language('ice', null), 'ice');
  });

  test('the original audio', () {
    String? pick(List<AudioTrack> t, [String original = '']) => TrackChoice.originalAudio(t, original)?.id;
    expect(pick([en, ja, itOriginal], 'ja'), '3', reason: 'called original');
    expect(pick([en, ja], 'ja'), '2', reason: 'known language');
    expect(pick([ja, en]), '1', reason: "the file's default");
    expect(pick([ja, en], 'fr'), '1', reason: 'no French track');
    expect(pick([comments, ja], 'ja'), '2', reason: 'no commentary');
    expect(pick([comments]), '4');
    expect(pick([]), isNull);
  });

  test('English subtitles only if the audio is in another language', () {
    String pick(AudioTrack? a, [List<SubtitleTrack> s = subs]) => TrackChoice.defaultSubtitle(s, a).id;
    expect(pick(en), 'no');
    expect(pick(ja), '3', reason: 'neither forced nor for the deaf');
    expect(pick(ja, [forced, sdh]), '1');
    expect(pick(ja, [forced]), '2');
    expect(pick(ja, [german]), 'no');
    expect(pick(const AudioTrack('9', null, null)), 'no', reason: 'language not given');
    expect(pick(null), 'no');
  });

  test('what is picked by hand counts for that title only', () {
    final a = TrackChoice.of('series A');
    expect(a.audio([en, ja], 'ja')!.id, '2');
    a.pickAudio(en);
    final next = TrackChoice.of('series A'); // the next episode
    expect(next.audio([ja, en], 'ja')!.id, '1');
    expect(next.audio([ja], 'ja')!.id, '2', reason: 'this episode has no English');
    expect(next.subtitle(subs, en).id, 'no');
    next.pickSubtitle(german);
    expect(next.subtitle(subs, en).id, '4');
    next.pickSubtitle(SubtitleTrack.no());
    expect(next.subtitle(subs, ja).id, 'no');
    final other = TrackChoice.of('series B');
    expect(other.audio([en, ja], 'ja')!.id, '2');
    expect(other.subtitle(subs, ja).id, '3');
  });
}
