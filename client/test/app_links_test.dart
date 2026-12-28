// Deep links from the web CTA: parsing is strict so a malformed URI never
// opens a channel or triggers pairing, and the Android intent targets the
// installed package with an encoded watch URI.
import 'package:client/services/app_links.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses the channel and normalizes an http server hint', () {
    final link = parseWatchLink(
      'playheadtv://watch?channel=3e484c67-797b-49a3-827f-3c70e30e089c'
      '&server=http%3A%2F%2Fexample.com%3A9394%2F',
    );
    expect(link, isNotNull);
    expect(link!.channelId, '3e484c67-797b-49a3-827f-3c70e30e089c');
    expect(link.server, 'http://example.com:9394');
  });

  test('accepts a link without a server and rejects the rest', () {
    expect(parseWatchLink('playheadtv://watch?channel=abc')?.channelId, 'abc');
    expect(parseWatchLink('https://watch?channel=abc'), isNull);
    expect(parseWatchLink('playheadtv://other?channel=abc'), isNull);
    expect(parseWatchLink('playheadtv://watch'), isNull);
    expect(parseWatchLink('playheadtv://watch?channel=abc/def'), isNull);
    expect(parseWatchLink('playheadtv://watch?channel=abc&server=javascript%3Aalert(1)'),
        isNull);
  });

  test('builds the custom scheme and the Android intent', () {
    expect(
      buildWatchAppLink(
        channelId: 'ch-1',
        serverUrl: 'https://tv.example.com',
        android: false,
      ),
      'playheadtv://watch?channel=ch-1&server=https%3A%2F%2Ftv.example.com',
    );
    final intent = buildWatchAppLink(
      channelId: 'ch-1',
      serverUrl: 'https://tv.example.com',
      android: true,
      fallbackUrl: 'https://tv.example.com/',
    );
    expect(intent, startsWith('intent://watch?channel=ch-1&server=https%3A%2F%2Ftv.example.com#Intent;'));
    expect(intent, contains('scheme=playheadtv;'));
    expect(intent, contains('package=$androidAppPackage;'));
    expect(intent, contains('S.browser_fallback_url=https%3A%2F%2Ftv.example.com%2F;'));
    expect(intent, endsWith('end'));
  });
}
