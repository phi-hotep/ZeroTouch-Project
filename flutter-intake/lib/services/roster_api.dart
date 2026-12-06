import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/roster_plan.dart';

/// A request the server (or the network) did not complete. [message] is
/// written for the person using the form.
class RosterApiException implements Exception {
  const RosterApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// What came back from `mode=apply`: either the run's result, or a refusal
/// (HTTP 409: nothing was written).
class ApplyOutcome {
  const ApplyOutcome({required this.result, this.refusalMessage});

  final ApplyResult result;
  final String? refusalMessage;

  bool get refused => result.refusal != null;
}

/// Builds `.../api/bulk-import` from the single-request endpoint
/// (`.../api/LifecycleHttp`): both triggers live in the same Function App and
/// take the same host key, so no new build-time value is needed (v2 rule 8).
Uri bulkImportUri(String functionUrl) {
  final u = Uri.parse(functionUrl.trim());
  final segments = u.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.isNotEmpty) segments.removeLast();
  return Uri(
    scheme: u.scheme,
    host: u.host,
    port: u.hasPort ? u.port : null,
    pathSegments: [...segments, 'bulk-import'],
  );
}

/// Client for `POST /api/bulk-import?mode=plan|apply` (roster as raw CSV).
class RosterApi {
  RosterApi({http.Client? client, String? functionUrl, String? functionKey})
      : _client = client ?? http.Client(),
        _functionUrl =
            functionUrl ?? const String.fromEnvironment('FUNCTION_URL'),
        _functionKey =
            functionKey ?? const String.fromEnvironment('FUNCTION_KEY');

  final http.Client _client;
  final String _functionUrl;
  final String _functionKey;

  /// The Azure front end cuts a request at about 230 s; apply is capped
  /// server-side to fit. Wait a little longer than that before giving up.
  static const applyTimeout = Duration(seconds: 250);
  static const planTimeout = Duration(seconds: 120);

  Future<RosterPlan> plan(String csv) async {
    final res = await _post({'mode': 'plan'}, csv, planTimeout);
    final body = _decode(res);
    if (res.statusCode == 200 &&
        body['ok'] == true &&
        body['plan'] is Map<String, dynamic>) {
      return RosterPlan.fromJson(body['plan'] as Map<String, dynamic>);
    }
    throw RosterApiException(_errorText(body, res), statusCode: res.statusCode);
  }

  Future<ApplyOutcome> apply(
    String csv, {
    bool confirmMassLeave = false,
  }) async {
    final res = await _post(
      {'mode': 'apply', if (confirmMassLeave) 'confirmMassLeave': 'true'},
      csv,
      applyTimeout,
      timeoutHint:
          'The run may still be finishing on the server: plan the same '
          'file again in a minute to see what was applied.',
    );
    final body = _decode(res);
    final result = body['result'];
    if ((res.statusCode == 200 || res.statusCode == 409) &&
        result is Map<String, dynamic>) {
      return ApplyOutcome(
        result: ApplyResult.fromJson(result),
        refusalMessage: res.statusCode == 409 ? _errorText(body, res) : null,
      );
    }
    throw RosterApiException(_errorText(body, res), statusCode: res.statusCode);
  }

  Future<http.Response> _post(
    Map<String, String> query,
    String csv,
    Duration timeout, {
    String? timeoutHint,
  }) async {
    if (_functionUrl.isEmpty) {
      throw StateError(
        'FUNCTION_URL is not set. Launch with '
        '--dart-define=FUNCTION_URL=https://....azurewebsites.net/api/LifecycleHttp',
      );
    }
    final uri = bulkImportUri(_functionUrl).replace(queryParameters: query);
    try {
      return await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'text/csv',
              if (_functionKey.isNotEmpty) 'x-functions-key': _functionKey,
            },
            body: csv,
          )
          .timeout(timeout);
    } on TimeoutException {
      throw RosterApiException(
        'No answer after ${timeout.inSeconds} s.${timeoutHint == null ? '' : ' $timeoutHint'}',
      );
    } catch (e) {
      throw RosterApiException('Network error: $e');
    }
  }

  static Map<String, dynamic> _decode(http.Response res) {
    try {
      final v = jsonDecode(res.body);
      if (v is Map<String, dynamic>) return v;
    } catch (_) {/* not JSON: handled below */}
    return const {};
  }

  static String _errorText(Map<String, dynamic> body, http.Response res) {
    final err = body['error'];
    if (err is String && err.isNotEmpty) return err;
    return switch (res.statusCode) {
      401 ||
      403 =>
        'The server refused the request (HTTP ${res.statusCode}): check the function key.',
      502 ||
      503 ||
      504 =>
        'The server did not answer in time (HTTP ${res.statusCode}). '
            'If this was an apply, plan the same file again to see what was applied.',
      _ => 'Unexpected response (HTTP ${res.statusCode}).',
    };
  }
}
