import 'package:client/playhead_api.dart';
import 'package:client/services/settings_service.dart';
import 'package:client/services/stream_selection_resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _none = StreamRuleCascade(steps: []);

TrackCandidate _audio(
  int index, {
  String? language,
  String? title,
  String? codec,
  int? channels,
}) =>
    TrackCandidate(
      index: index,
      language: language,
      title: title,
      codec: codec,
      channels: channels,
    );

void main() {
  test('a tier 1 identity matches the same track and survives a reordered list', () {
    const identity = TrackIdentity(
      language: 'por',
      title: 'Dublado',
      codec: 'ac3',
      channels: 6,
    );
    final tracks = [
      _audio(0, language: 'eng', codec: 'aac', channels: 2),
      _audio(1, language: 'por', title: 'Dublado', codec: 'ac3', channels: 6),
    ];
    final same = StreamSelectionResolver.resolve(
      audioTracks: tracks,
      subtitleTracks: const [],
      tierOneOverride: const TierOneOverride(
        audioIndex: 1,
        audioIdentity: identity,
      ),
      userRules: _none,
      channelRules: _none,
      globalRules: _none,
    );
    expect(same.audioTracks, [1]);

    // The current item lists the same track first: the stored position 1 must
    // not select the English track now sitting there.
    final reordered = [
      _audio(0, language: 'por', title: 'Dublado', codec: 'ac3', channels: 6),
      _audio(1, language: 'eng', codec: 'aac', channels: 2),
    ];
    final moved = StreamSelectionResolver.resolve(
      audioTracks: reordered,
      subtitleTracks: const [],
      tierOneOverride: const TierOneOverride(
        audioIndex: 1,
        audioIdentity: identity,
      ),
      userRules: _none,
      channelRules: _none,
      globalRules: _none,
    );
    expect(moved.audioTracks, [0]);
  });

  test('a tier 1 identity from another item does not apply its raw index', () {
    final tracks = [
      _audio(0, language: 'eng', codec: 'aac', channels: 2),
      _audio(1, language: 'spa', codec: 'ac3', channels: 6),
    ];
    final selection = StreamSelectionResolver.resolve(
      audioTracks: tracks,
      subtitleTracks: const [],
      tierOneOverride: const TierOneOverride(
        audioIndex: 1,
        audioIdentity: TrackIdentity(
          language: 'por',
          title: 'Dublado',
          codec: 'ac3',
          channels: 6,
        ),
      ),
      userRules: const StreamRuleCascade(steps: [
        StreamRuleStep(
          audioLanguage: 'eng',
          subtitleLanguage: null,
          titleBlocklist: [],
          titleAllowlist: [],
        ),
      ]),
      channelRules: _none,
      globalRules: _none,
    );
    // Falls through to the cascade instead of applying index 1 to the Spanish
    // track of the new item.
    expect(selection.audioTracks, [0]);
  });

  test('subtitle None is always explicit and bypasses identity matching', () {
    final selection = StreamSelectionResolver.resolve(
      audioTracks: [_audio(0, language: 'eng')],
      subtitleTracks: [
        TrackCandidate(index: 0, language: 'eng', streamIndex: 4),
      ],
      tierOneOverride: const TierOneOverride(
        subtitleIndex: -1,
        subtitleIdentity: TrackIdentity(language: 'eng'),
      ),
      userRules: const StreamRuleCascade(steps: [
        StreamRuleStep(
          audioLanguage: 'eng',
          subtitleLanguage: 'eng',
          titleBlocklist: [],
          titleAllowlist: [],
        ),
      ]),
      channelRules: _none,
      globalRules: _none,
    );
    expect(selection.subtitleTracks, isEmpty);
  });

  test('a raw tier 1 index without an identity is never applied blindly', () {
    final selection = StreamSelectionResolver.resolve(
      audioTracks: [
        _audio(0, language: 'eng'),
        _audio(1, language: 'por'),
      ],
      subtitleTracks: const [],
      tierOneOverride: const TierOneOverride(audioIndex: 1),
      userRules: const StreamRuleCascade(steps: [
        StreamRuleStep(
          audioLanguage: 'eng',
          subtitleLanguage: null,
          titleBlocklist: [],
          titleAllowlist: [],
        ),
      ]),
      channelRules: _none,
      globalRules: _none,
    );
    // It cannot be verified against this item's tracks, so the cascade picks.
    expect(selection.audioTracks, [0]);
  });

  test('SettingsService writes and reads the track identity with the override', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs, isTelevision: false);
    const identity = TrackIdentity(
      language: 'por',
      title: 'Dublado',
      codec: 'ac3',
      channels: 6,
    );
    await settings.setAudioTrackOverride('channel-1', 2, identity: identity);
    expect(settings.getAudioTrackOverride('channel-1'), 2);
    final stored = settings.getAudioTrackIdentity('channel-1');
    expect(stored, isNotNull);
    expect(stored!.matches(const TrackCandidate(
      index: 0,
      language: 'por',
      title: 'Dublado',
      codec: 'ac3',
      channels: 6,
    )), isTrue);
    expect(stored.matches(const TrackCandidate(
      index: 0,
      language: 'por',
      title: 'Dublado',
      codec: 'aac',
      channels: 2,
    )), isFalse);

    await settings.setSubtitleTrackOverride('channel-1', -1);
    expect(settings.getSubtitleTrackOverride('channel-1'), -1);
    expect(settings.getSubtitleTrackIdentity('channel-1'), isNull);
  });
}
