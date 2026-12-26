import 'dart:async';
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

  test('concurrent ensureChannelRules shares one request per channel', () async {
    var calls = 0;
    final gate = Completer<http.Response>();
    final client = MockClient((request) {
      calls++;
      expect(request.url.queryParameters, {
        'scope_type': 'channel',
        'scope_id': 'channel-1',
      });
      return gate.future;
    });
    final api = PlayheadApi(
      baseUrl: 'http://backend',
      deviceToken: 'device-token',
      client: client,
    );
    final service = StreamPreferencesService(
      await SharedPreferences.getInstance(),
      api,
      budget: const Duration(milliseconds: 500),
    );
    final first = service.ensureChannelRules('channel-1');
    final second = service.ensureChannelRules('channel-1');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(calls, 1, reason: 'two loads of one channel must share the in-flight request');
    gate.complete(http.Response(
      jsonEncode({
        'rules': {
          'steps': [
            {'audio_language': 'por'},
          ],
        },
      }),
      200,
    ));
    final results = await Future.wait([first, second]);
    expect(results[0].steps.single.audioLanguage, 'por');
    expect(identical(results[0], results[1]), isTrue);
    expect(calls, 1);
    service.dispose();
  });

  test('an unreachable config failure is cached for a short window, then retried', () async {
    var calls = 0;
    var fail = true;
    final client = MockClient((request) async {
      calls++;
      if (fail) throw Exception('offline');
      return http.Response(
        jsonEncode({
          'rules': {
            'steps': [
              {'audio_language': 'eng'},
            ],
          },
        }),
        200,
      );
    });
    final api = PlayheadApi(
      baseUrl: 'http://backend',
      deviceToken: 'device-token',
      client: client,
    );
    final service = StreamPreferencesService(
      await SharedPreferences.getInstance(),
      api,
      budget: const Duration(milliseconds: 200),
      failureWindow: const Duration(milliseconds: 60),
    );
    expect((await service.ensureChannelRules('channel-2')).steps, isEmpty);
    expect(calls, 1);
    // Within the failure window: no second request.
    expect((await service.ensureChannelRules('channel-2')).steps, isEmpty);
    expect(calls, 1, reason: 'a failure must not be retried on every zap');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    fail = false;
    final rules = await service.ensureChannelRules('channel-2');
    expect(calls, 2, reason: 'the retry window must expire');
    expect(rules.steps.single.audioLanguage, 'eng');
    service.dispose();
  });

  test('the request budget bounds the network call, not only the caller wait', () async {
    final watch = Stopwatch()..start();
    final client = MockClient((request) async {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      return http.Response(jsonEncode({'rules': {'steps': []}}), 200);
    });
    final api = PlayheadApi(
      baseUrl: 'http://backend',
      deviceToken: 'device-token',
      client: client,
    );
    final service = StreamPreferencesService(
      await SharedPreferences.getInstance(),
      api,
      budget: const Duration(milliseconds: 40),
      failureWindow: const Duration(milliseconds: 10),
    );
    final rules = await service.ensureChannelRules('channel-3');
    expect(rules.steps, isEmpty);
    expect(
      watch.elapsedMilliseconds,
      lessThan(250),
      reason: 'the HTTP request itself must be cancelled/timed out at the budget',
    );
    service.dispose();
  });
}
