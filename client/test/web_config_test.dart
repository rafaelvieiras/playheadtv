import 'package:flutter_test/flutter_test.dart';

import 'package:client/config/web_config.dart';

void main() {
  test('the URL query sets known settings with their proper types', () {
    final config = parseWebConfig(
      query: '?playhead_base_url=http://tv.example.com:9394&working_set_size=8'
          '&start_fullscreen=0&video_decoders=CUDA,FFmpeg&loudness_target_lufs=-14.5'
          '&jellyfin_api_key=key-value',
    );
    expect(config['playhead_base_url'], 'http://tv.example.com:9394');
    expect(config['working_set_size'], 8);
    expect(config['start_fullscreen'], isFalse);
    expect(config['video_decoders'], ['CUDA', 'FFmpeg']);
    expect(config['loudness_target_lufs'], -14.5);
    expect(config['jellyfin_api_key'], 'key-value');
  });

  test('unknown query parameters and malformed values are ignored', () {
    final config = parseWebConfig(
      query: '?utm_source=x&code=ABCD&working_set_size=many&start_fullscreen=maybe'
          '&loudness_target_lufs=NaN&video_decoders=%20,%20&jellyfin_url=',
    );
    expect(config.containsKey('utm_source'), isFalse);
    expect(config.containsKey('code'), isFalse);
    expect(config.containsKey('working_set_size'), isFalse);
    expect(config.containsKey('start_fullscreen'), isFalse);
    expect(config.containsKey('loudness_target_lufs'), isFalse);
    expect(config.containsKey('video_decoders'), isFalse);
    expect(config['jellyfin_url'], '', reason: 'an empty string is an explicit value');
  });

  test('stored JSON is the base config and the query wins per key', () {
    final config = parseWebConfig(
      storedJson: '{"playhead_base_url":"http://stored:9394","working_set_size":3,"auto_update":false}',
      query: '?playhead_base_url=http://query:9394&loudness_enabled=yes',
    );
    expect(config['playhead_base_url'], 'http://query:9394');
    expect(config['working_set_size'], 3);
    expect(config['auto_update'], isFalse);
    expect(config['loudness_enabled'], isTrue);
  });

  test('malformed stored JSON and malformed query encoding degrade to empty', () {
    expect(parseWebConfig(storedJson: 'not json'), isEmpty);
    expect(parseWebConfig(storedJson: '[1,2]'), isEmpty);
    expect(parseWebConfig(query: '?jellyfin_url=%E0%A4%A'), isEmpty);
  });

  test('a query without the leading question mark is accepted', () {
    expect(parseWebConfig(query: 'working_set_size=5')['working_set_size'], 5);
  });
}
