// Production `dart:io` transport for the OpenAI-compatible provider client
// (`aiProviderClient.dart`).
//
// Kept in a separate file so the client itself never imports `dart:io` and
// stays web-safe. This transport performs real network I/O and is therefore
// intentionally NOT covered by the mocked unit tests (no live sockets in
// tests, per contract); it is thin glue over [HttpClient] whose behavior
// (endpoint join, timeouts, error mapping, cancellation, retries) is owned
// and fully tested in the client.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'aiProviderClient.dart';

/// `dart:io`-backed [AiHttpTransport] for production wiring. Not used by tests.
class DartIoAiTransport implements AiHttpTransport {
  HttpClient? _client;

  @override
  void cancel() {
    _client?.close(force: true);
  }

  @override
  Future<AiHttpRawResponse> postJson(
    Uri url, {
    required Map<String, String> headers,
    required String body,
    required Duration connectTimeout,
    required Duration receiveTimeout,
  }) async {
    final HttpClient client = HttpClient()..connectionTimeout = connectTimeout;
    _client = client;
    try {
      final HttpClientRequest request = await client.postUrl(url);
      headers.forEach(request.headers.set);
      request.write(body);
      final HttpClientResponse response = await request.close().timeout(
        receiveTimeout,
      );
      final String responseBody = await response
          .transform(utf8.decoder)
          .join()
          .timeout(receiveTimeout);
      final Map<String, String> responseHeaders = <String, String>{};
      response.headers.forEach((String name, List<String> values) {
        responseHeaders[name.toLowerCase()] = values.join(', ');
      });
      return AiHttpRawResponse(
        statusCode: response.statusCode,
        headers: responseHeaders,
        body: responseBody,
      );
    } finally {
      client.close(force: true);
      if (identical(_client, client)) _client = null;
    }
  }
}
