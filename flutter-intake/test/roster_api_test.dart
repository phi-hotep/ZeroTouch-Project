import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zerotouch_intake/services/roster_api.dart';

import 'roster_fixtures.dart';

const _url = 'https://func.example.net/api/LifecycleHttp';

void main() {
  late List<http.Request> sent;

  RosterApi api(int status, Object body) => RosterApi(
        functionUrl: _url,
        functionKey: 'k3y',
        client: MockClient((req) async {
          sent.add(req);
          return http.Response(
            body is String ? body : jsonEncode(body),
            status,
          );
        }),
      );

  setUp(() => sent = []);

  test('plan posts raw CSV with the key to mode=plan', () async {
    final plan =
        await api(200, {'ok': true, 'mode': 'plan', 'plan': planJson()})
            .plan('employeeId\nE1');
    expect(plan.summary.join, 2);
    final req = sent.single;
    expect(
      req.url.toString(),
      'https://func.example.net/api/bulk-import?mode=plan',
    );
    expect(req.headers['content-type'], startsWith('text/csv'));
    expect(req.headers['x-functions-key'], 'k3y');
    expect(req.body, 'employeeId\nE1');
  });

  test('plan surfaces the server error message (400)', () async {
    expect(
      () => api(400, {
        'ok': false,
        'error': "The roster is missing the required column 'surname'.",
      }).plan('x'),
      throwsA(
        isA<RosterApiException>()
            .having((e) => e.message, 'message', contains('surname'))
            .having((e) => e.statusCode, 'statusCode', 400),
      ),
    );
  });

  test('a non-JSON gateway timeout gets a readable message', () async {
    expect(
      () => api(504, '<html>Gateway Timeout</html>').plan('x'),
      throwsA(
        isA<RosterApiException>().having(
          (e) => e.message,
          'message',
          contains('did not answer in time'),
        ),
      ),
    );
  });

  test('apply sends confirmMassLeave only when confirmed', () async {
    final a = api(200, {'ok': true, 'mode': 'apply', 'result': applyJson()});
    await a.apply('csv');
    await a.apply('csv', confirmMassLeave: true);
    expect(sent[0].url.queryParameters, {'mode': 'apply'});
    expect(
      sent[1].url.queryParameters,
      {'mode': 'apply', 'confirmMassLeave': 'true'},
    );
  });

  test('apply 200 returns the result', () async {
    final out =
        await api(200, {'ok': true, 'mode': 'apply', 'result': applyJson()})
            .apply('csv');
    expect(out.refused, isFalse);
    expect(out.result.summary.applied, 4);
  });

  test('apply 409 is a refusal, not an exception', () async {
    final out = await api(409, {
      'ok': false,
      'mode': 'apply',
      'error': '5 of 40 active managed users would be offboarded.',
      'result': applyJson(refusal: {'code': 'massLeave', 'message': 'm'}),
    }).apply('csv');
    expect(out.refused, isTrue);
    expect(out.result.refusal!.code, 'massLeave');
    expect(out.refusalMessage, contains('5 of 40'));
  });

  test('missing FUNCTION_URL fails fast', () {
    expect(() => RosterApi(functionUrl: '').plan('x'), throwsStateError);
  });
}
