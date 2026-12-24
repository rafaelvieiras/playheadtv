import 'dart:convert';

import 'package:client/playhead_api.dart';
import 'package:client/services/stream_preferences_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a device token refresh reads the global rules and meta, never /me', () async {
    final calls = <String>[];
    final client = MockClient((request) async {
      calls.add('${request.method} ${request.url.path}');
      expect(request.headers['Authorization'], 'Bearer device-token');
      switch (request.url.path) {
        case '/stream-preferences/config':
          expect(request.url.queryParameters, {'scope_type': 'global'});
          return http.Response(
            jsonEncode({
              'rules': {
                'steps': [
                  {'audio_language': 'por', 'subtitle_language': 'eng'},
                ],
              },
            }),
            200,
          );
        case '/stream-preferences/meta':
          return http.Response(jsonEncode({'revision': 42}), 200);
        default:
          fail('unexpected request ${request.url.path}');
      }
    });
    final api = PlayheadApi(
      baseUrl: 'http://backend',
      deviceToken: 'device-token',
      client: client,
    );
    final service = StreamPreferencesService(
      await SharedPreferences.getInstance(),
      api,
    );
    await service.refreshAll();
    expect(calls, containsAll([
      'GET /stream-preferences/config',
      'GET /stream-preferences/meta',
    ]));
    expect(calls.where((c) => c == 'GET /stream-preferences/me'), isEmpty);
    expect(service.globalRules.steps.single.audioLanguage, 'por');
    expect(service.cachedRevision, 42);
    expect(service.hasCachedRules, isTrue);
    expect(service.userRules.steps, isEmpty);
    service.dispose();
  });
}
