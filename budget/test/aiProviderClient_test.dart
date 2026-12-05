// Mocked tests for `budget/lib/struct/aiProviderClient.dart`.
//
// Dependency-free on purpose: no `package:flutter_test` import, only a
// relative import plus Dart SDK libraries, so this file runs with plain
// `dart budget/test/aiProviderClient_test.dart` even when `flutter pub get`
// cannot resolve (pre-existing `intl` pin failure, unrelated to this lane).
// It is named `*_test.dart` so `flutter test` also picks it up once
// resolution works. No test opens a real socket: every case uses
// [ScriptedTransport]. No live inference.
//
// Fixture coverage (review-fixtures.md §3.2): P-01…P-14.

import 'dart:async';
import 'dart:convert';

import '../lib/struct/aiProviderClient.dart';

int _passed = 0;
int _failed = 0;
final List<String> _allErrorText = <String>[];

/// Every transport constructed by this file registers here, so the run can
/// assert that only fakes were ever used (P-14 hermeticity).
final List<AiHttpTransport> _transportsUsed = <AiHttpTransport>[];

void check(String name, bool condition) {
  if (condition) {
    _passed++;
  } else {
    _failed++;
    print('FAIL: $name');
  }
}

Future<AiProviderError?> captureError(Future<void> Function() fn) async {
  try {
    await fn();
  } on AiProviderError catch (e) {
    _allErrorText.add('$e');
    return e;
  }
  return null;
}

Future<void> checkThrows(
  String name,
  AiProviderErrorKind kind,
  Future<void> Function() fn, {
  String? messageContains,
}) async {
  final AiProviderError? e = await captureError(fn);
  check('$name [throws]', e != null);
  if (e != null) {
    check('$name [kind $kind]', e.kind == kind);
    if (messageContains != null) {
      check(
        '$name [message mentions $messageContains]',
        e.message.contains(messageContains),
      );
    }
  }
}

/// Scripted fake transport: each call consumes the next step, which is
/// either an [AiHttpRawResponse] or an [Exception] to throw. Captures the
/// last request for payload-shape assertions.
class ScriptedTransport implements AiHttpTransport {
  final List<Object> script;
  int calls = 0;
  Uri? lastUrl;
  Map<String, String>? lastHeaders;
  String? lastBody;

  ScriptedTransport(this.script) {
    _transportsUsed.add(this);
  }

  @override
  void cancel() {}

  @override
  Future<AiHttpRawResponse> postJson(
    Uri url, {
    required Map<String, String> headers,
    required String body,
    required Duration connectTimeout,
    required Duration receiveTimeout,
  }) async {
    calls++;
    lastUrl = url;
    lastHeaders = Map<String, String>.from(headers);
    lastBody = body;
    final Object step = calls <= script.length
        ? script[calls - 1]
        : script.last;
    if (step is Exception) throw step;
    return step as AiHttpRawResponse;
  }
}

AiHttpRawResponse jsonResponse(
  int status,
  String body, {
  Map<String, String>? headers,
}) => AiHttpRawResponse(
  statusCode: status,
  headers: headers ?? const {},
  body: body,
);

String okBody(String content) => jsonEncode({
  'choices': [
    {
      'message': {'role': 'assistant', 'content': content},
    },
  ],
});

const String fakeKey = 'sk-test-secret-key-123';

AiProviderConfig baseConfig({
  String baseUrl = 'https://api.example.com/v1',
  String apiKey = fakeKey,
  String model = 'test-model',
  bool allowInsecureLocal = false,
  int maxRetries = 2,
}) => AiProviderConfig(
  baseUrl: baseUrl,
  apiKey: apiKey,
  model: model,
  allowInsecureLocal: allowInsecureLocal,
  maxRetries: maxRetries,
  connectTimeout: const Duration(seconds: 2),
  receiveTimeout: const Duration(seconds: 2),
  maxRetryDelay: const Duration(seconds: 5),
);

Future<void> main() async {
  // P-01: endpoint normalization.
  final Map<String, String> variants = {
    'https://api.example.com': 'https://api.example.com/v1/chat/completions',
    'https://api.example.com/': 'https://api.example.com/v1/chat/completions',
    'https://api.example.com/v1': 'https://api.example.com/v1/chat/completions',
    'https://api.example.com/v1/':
        'https://api.example.com/v1/chat/completions',
    'https://api.example.com/v1/chat/completions':
        'https://api.example.com/v1/chat/completions',
    '  https://api.example.com/v1/  ':
        'https://api.example.com/v1/chat/completions',
    'HTTPS://API.EXAMPLE.COM/V1': 'https://api.example.com/v1/chat/completions',
    'https://api.example.com:8443/v1':
        'https://api.example.com:8443/v1/chat/completions',
  };
  variants.forEach((String input, String expected) {
    check(
      'P-01 normalize "$input"',
      normalizeCompletionsUri(input).toString() == expected,
    );
  });

  // P-01: credentials/query/fragment are stripped, never sent.
  final Uri stripped = normalizeCompletionsUri(
    'https://user:pass@api.example.com/v1?debug=1#frag',
  );
  check(
    'P-01 strips userinfo/query/fragment',
    stripped.toString() == 'https://api.example.com/v1/chat/completions',
  );

  // P-01: non-URLs are validation errors before any request.
  for (final String bad in [
    '',
    '   ',
    'not a url',
    'ftp://api.example.com/v1',
    '/relative/path',
    'https://',
  ]) {
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(200, okBody('hi')),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(baseUrl: bad),
      transport: t,
    );
    await checkThrows(
      'P-01 invalid "$bad", AiProviderErrorKind.invalidConfig',
      AiProviderErrorKind.invalidConfig,
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: 'hi'),
      ]),
    );
    check('P-01 invalid "$bad" [no request]', t.calls == 0);
  }

  // P-02: private/loopback plain-http refused by default.
  for (final String local in [
    'http://192.168.1.10:1234/v1',
    'http://10.0.2.2:8080/v1',
    'http://localhost:11434/v1',
    'http://127.0.0.1:11434/v1',
    'http://[::1]:11434/v1',
  ]) {
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(200, okBody('hi')),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(baseUrl: local),
      transport: t,
    );
    await checkThrows(
      'P-02 refused "$local"',
      AiProviderErrorKind.insecureEndpoint,
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: 'hi'),
      ]),
    );
    check('P-02 refused "$local" [no request]', t.calls == 0);
  }

  // P-02: explicit opt-in allows loopback/LAN http; public http stays refused.
  for (final String local in [
    'http://localhost:11434/v1',
    'http://127.0.0.1:11434/v1',
    'http://192.168.1.10:1234/v1',
  ]) {
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(200, okBody('local-ok')),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(baseUrl: local, allowInsecureLocal: true),
      transport: t,
    );
    final AiProviderResult r = await client.completeChat(const [
      AiChatMessage(role: 'user', content: 'hi'),
    ]);
    check('P-02 opt-in allows "$local"', r.text == 'local-ok' && t.calls == 1);
  }
  {
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(200, okBody('hi')),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(
        baseUrl: 'http://example.com/v1',
        allowInsecureLocal: true,
      ),
      transport: t,
    );
    await checkThrows(
      'P-02 public http refused even with opt-in',
      AiProviderErrorKind.insecureEndpoint,
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: 'hi'),
      ]),
    );
    check('P-02 public http [no request]', t.calls == 0);
  }
  {
    // P-02: https to a private host is fine (encrypted).
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(200, okBody('tls-ok')),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(baseUrl: 'https://192.168.1.10:8443/v1'),
      transport: t,
    );
    final AiProviderResult r = await client.completeChat(const [
      AiChatMessage(role: 'user', content: 'hi'),
    ]);
    check('P-02 https to LAN allowed', r.text == 'tls-ok');
  }

  // P-02 unit checks for the host classifier.
  for (final String h in [
    'localhost',
    'LOCALHOST',
    'a.localhost',
    '127.0.0.1',
    '127.9.9.9',
    '10.0.2.2',
    '172.16.0.1',
    '172.31.255.255',
    '192.168.0.5',
    '169.254.10.20',
    '0.0.0.0',
    '::1',
    '::ffff:127.0.0.1',
    'fe80::1',
  ]) {
    check('P-02 loopback/private "$h"', isLoopbackOrPrivateHost(h));
  }
  check('P-02 172.15 not private', !isLoopbackOrPrivateHost('172.15.0.1'));
  check('P-02 172.32 not private', !isLoopbackOrPrivateHost('172.32.0.1'));
  for (final String h in ['example.com', '8.8.8.8', '1.2.3.4']) {
    check('P-02 public "$h"', !isLoopbackOrPrivateHost(h));
  }

  // P-03: missing field -> validation error naming it, no request, no fallback.
  final List<Map<String, String>> missing = [
    {'field': 'baseUrl', 'baseUrl': '  ', 'apiKey': fakeKey, 'model': 'm'},
    {
      'field': 'apiKey',
      'baseUrl': 'https://x.test/v1',
      'apiKey': '',
      'model': 'm',
    },
    {
      'field': 'model',
      'baseUrl': 'https://x.test/v1',
      'apiKey': fakeKey,
      'model': '',
    },
  ];
  for (final Map<String, String> m in missing) {
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(200, okBody('hi')),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(
        baseUrl: m['baseUrl']!,
        apiKey: m['apiKey']!,
        model: m['model']!,
      ),
      transport: t,
    );
    await checkThrows(
      'P-03 missing ${m['field']}',
      AiProviderErrorKind.invalidConfig,
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: 'hi'),
      ]),
      messageContains: m['field'],
    );
    check('P-03 missing ${m['field']} [no request, no fallback]', t.calls == 0);
  }

  // P-03b: message validation happens before any request.
  {
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(200, okBody('hi')),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(),
      transport: t,
    );
    await checkThrows(
      'P-03 empty messages',
      AiProviderErrorKind.invalidConfig,
      () => client.completeChat(const []),
    );
    await checkThrows(
      'P-03 empty content',
      AiProviderErrorKind.invalidConfig,
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: '  '),
      ]),
    );
    check('P-03 bad messages [no request]', t.calls == 0);
  }

  // P-04: 401/403 surface as auth errors without retry and without the key.
  for (final int status in [401, 403]) {
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(status, '{"error": {"message": "bad key"}}'),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(),
      transport: t,
    );
    final AiProviderError? e = await captureError(
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: 'hi'),
      ]),
    );
    check(
      'P-04 $status [kind unauthorized]',
      e != null && e.kind == AiProviderErrorKind.unauthorized,
    );
    check('P-04 $status [no retry]', t.calls == 1);
    check(
      'P-04 $status [message safe]',
      e != null && !e.message.contains(fakeKey),
    );
  }

  // P-05: 429 with Retry-After is bounded and clamped, never a tight loop.
  {
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(
        429,
        '{"error": "slow down"}',
        headers: {'retry-after': '60'},
      ),
      jsonResponse(
        429,
        '{"error": "slow down"}',
        headers: {'retry-after': '60'},
      ),
      jsonResponse(
        429,
        '{"error": "slow down"}',
        headers: {'retry-after': '60'},
      ),
    ]);
    final List<Duration> sleeps = <Duration>[];
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(),
      transport: t,
      sleeper: (Duration d) async => sleeps.add(d),
    );
    final AiProviderError? e = await captureError(
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: 'hi'),
      ]),
    );
    check(
      'P-05 [kind rateLimited]',
      e != null && e.kind == AiProviderErrorKind.rateLimited,
    );
    check('P-05 [bounded: 3 attempts]', t.calls == 3);
    check(
      'P-05 [Retry-After clamped to maxRetryDelay]',
      sleeps.length == 2 &&
          sleeps.every((Duration d) => d == const Duration(seconds: 5)),
    );
  }
  {
    // 429 without a header falls back to a bounded 1s delay.
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(429, 'busy'),
      jsonResponse(200, okBody('recovered')),
    ]);
    final List<Duration> sleeps = <Duration>[];
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(maxRetries: 1),
      transport: t,
      sleeper: (Duration d) async => sleeps.add(d),
    );
    final AiProviderResult r = await client.completeChat(const [
      AiChatMessage(role: 'user', content: 'hi'),
    ]);
    check(
      'P-05 no-header retry recovers',
      r.text == 'recovered' && t.calls == 2 && sleeps.length == 1,
    );
  }

  // P-06: 5xx then success; all-5xx exhausts the budget and surfaces cleanly.
  {
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(500, 'boom'),
      jsonResponse(503, 'boom'),
      jsonResponse(200, okBody('recovered')),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(),
      transport: t,
      sleeper: (_) async {},
    );
    final AiProviderResult r = await client.completeChat(const [
      AiChatMessage(role: 'user', content: 'hi'),
    ]);
    check('P-06 5xx then success', r.text == 'recovered' && t.calls == 3);
  }
  {
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(500, 'boom'),
      jsonResponse(502, 'boom'),
      jsonResponse(503, 'boom'),
      jsonResponse(200, okBody('too late')),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(),
      transport: t,
      sleeper: (_) async {},
    );
    final AiProviderError? e = await captureError(
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: 'hi'),
      ]),
    );
    check(
      'P-06 [kind server]',
      e != null && e.kind == AiProviderErrorKind.server,
    );
    check('P-06 [capped at 3 attempts, no infinite retry]', t.calls == 3);
  }

  // P-07: malformed shapes map to typed parse errors, never crashes.
  final List<Map<String, String>> malformed = [
    {'name': 'not json', 'body': 'not json {'},
    {'name': 'sse bytes', 'body': 'data: {"x": 1}\n\ndata: [DONE]\n\n'},
    {'name': 'json array', 'body': '[]'},
    {'name': 'empty choices', 'body': '{"choices": []}'},
    {'name': 'choice not object', 'body': '{"choices": [42]}'},
    {'name': 'missing message', 'body': '{"choices": [{}]}'},
    {'name': 'null content', 'body': '{"choices": [{"message": {}}]}'},
    {
      'name': 'non-string content',
      'body': '{"choices": [{"message": {"content": 42}}]}',
    },
  ];
  for (final Map<String, String> m in malformed) {
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(200, m['body']!),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(),
      transport: t,
    );
    await checkThrows(
      'P-07 ${m['name']}',
      AiProviderErrorKind.invalidResponse,
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: 'hi'),
      ]),
    );
  }

  // P-08: timeouts map to timeout errors; cancellation is honored.
  {
    final ScriptedTransport t = ScriptedTransport([TimeoutException('x')]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(),
      transport: t,
    );
    await checkThrows(
      'P-08 TimeoutException -> timeout',
      AiProviderErrorKind.timeout,
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: 'hi'),
      ]),
    );
  }
  {
    // Pre-cancelled: no request, immediate cancelled error.
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(200, okBody('hi')),
    ]);
    final AiCancellationToken token = AiCancellationToken()..cancel();
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(),
      transport: t,
    );
    await checkThrows(
      'P-08 pre-cancelled',
      AiProviderErrorKind.cancelled,
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: 'hi'),
      ], cancelToken: token),
    );
    check('P-08 pre-cancelled [no request]', t.calls == 0);
  }
  {
    // Cancelled during the retry sleep: no further attempts.
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(429, 'busy'),
      jsonResponse(200, okBody('too late')),
    ]);
    final AiCancellationToken token = AiCancellationToken();
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(),
      transport: t,
      sleeper: (Duration d) async {
        token.cancel();
      },
    );
    await checkThrows(
      'P-08 cancel during backoff',
      AiProviderErrorKind.cancelled,
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: 'hi'),
      ], cancelToken: token),
    );
    check('P-08 cancel during backoff [1 attempt only]', t.calls == 1);
  }
  {
    // Transport failure maps to network, never leaks the key.
    final ScriptedTransport t = ScriptedTransport([
      Exception('connection refused'),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(),
      transport: t,
    );
    final AiProviderError? e = await captureError(
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: 'hi'),
      ]),
    );
    check(
      'P-08 [kind network]',
      e != null && e.kind == AiProviderErrorKind.network,
    );
  }

  // P-09: exact request shape — bearer auth, JSON body with only the
  // configured model and the caller's messages, nothing extra.
  {
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(200, okBody('ok')),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(),
      transport: t,
    );
    await client.completeChat(const [
      AiChatMessage(role: 'system', content: 'parse receipts'),
      AiChatMessage(role: 'user', content: 'Total 12.50'),
    ]);
    check('P-09 [one request]', t.calls == 1);
    check(
      'P-09 [endpoint joined]',
      t.lastUrl.toString() == 'https://api.example.com/v1/chat/completions',
    );
    check(
      'P-09 [bearer auth]',
      t.lastHeaders!['Authorization'] == 'Bearer $fakeKey',
    );
    check(
      'P-09 [json content type]',
      t.lastHeaders!['Content-Type'] == 'application/json',
    );
    final Object? decodedBody = jsonDecode(t.lastBody!);
    check('P-09 [body is a JSON object]', decodedBody is Map<String, dynamic>);
    final Map<String, dynamic> bodyJson = decodedBody as Map<String, dynamic>;
    check(
      'P-09 [body has exactly model+messages]',
      bodyJson.keys.toSet().containsAll({'model', 'messages'}) &&
          bodyJson.keys.length == 2,
    );
    check('P-09 [model verbatim]', bodyJson['model'] == 'test-model');
    final Object? messagesJson = bodyJson['messages'];
    check(
      'P-09 [messages pass through exactly]',
      messagesJson is List &&
          messagesJson.length == 2 &&
          (messagesJson[0] as Map)['role'] == 'system' &&
          (messagesJson[0] as Map)['content'] == 'parse receipts' &&
          (messagesJson[1] as Map)['role'] == 'user' &&
          (messagesJson[1] as Map)['content'] == 'Total 12.50',
    );
  }

  // P-10: the key is absent from logs, errors, and config debug output.
  check(
    'P-10 [config toString redacted]',
    !baseConfig().toString().contains(fakeKey),
  );
  check('P-10 [withoutKey clears]', baseConfig().withoutKey().apiKey.isEmpty);
  // (All captured error strings are swept for the key at the end, P-10 sweep.)

  // P-11: empty-string content is a failure, not a valid insight.
  {
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(200, okBody('')),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(),
      transport: t,
    );
    await checkThrows(
      'P-11 empty content',
      AiProviderErrorKind.emptyResponse,
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: 'hi'),
      ]),
    );
  }

  // P-12: concurrent calls are independent — no interleaved state.
  {
    final Map<String, Completer<AiHttpRawResponse>> gates = {
      'first': Completer<AiHttpRawResponse>(),
      'second': Completer<AiHttpRawResponse>(),
    };
    final ConcurrencyFake transport = ConcurrencyFake(gates);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(),
      transport: transport,
    );
    final Future<AiProviderResult> a = client.completeChat(const [
      AiChatMessage(role: 'user', content: 'first'),
    ]);
    final Future<AiProviderResult> b = client.completeChat(const [
      AiChatMessage(role: 'user', content: 'second'),
    ]);
    // Complete the second request first: results must still match callers.
    gates['second']!.complete(jsonResponse(200, okBody('two')));
    gates['first']!.complete(jsonResponse(200, okBody('one')));
    final List<AiProviderResult> results = await Future.wait([a, b]);
    check(
      'P-12 [no interleave]',
      results[0].text == 'one' && results[1].text == 'two',
    );
  }

  // P-13: non-OpenAI shapes are pinned (deterministic join, documented as
  // unsupported) and surface server errors without crashing.
  {
    check(
      'P-13 googleapis join pinned',
      normalizeCompletionsUri(
            'https://generativelanguage.googleapis.com/v1beta',
          ).toString() ==
          'https://generativelanguage.googleapis.com/v1beta/chat/completions',
    );
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(404, '{"error": "not found"}'),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(
        baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
      ),
      transport: t,
    );
    final AiProviderError? e = await captureError(
      () => client.completeChat(const [
        AiChatMessage(role: 'user', content: 'hi'),
      ]),
    );
    check('P-13 [no crash, typed error]', e != null);
  }

  // Local unauthenticated OpenAI-compatible servers: explicit local opt-in,
  // no placeholder API key and no Authorization header.
  {
    final ScriptedTransport t = ScriptedTransport([
      jsonResponse(200, okBody('local-no-key')),
    ]);
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(
        baseUrl: 'http://127.0.0.1:8080/v1',
        apiKey: '',
        allowInsecureLocal: true,
      ),
      transport: t,
    );
    final AiProviderResult r = await client.completeChat(const [
      AiChatMessage(role: 'user', content: 'local test'),
    ]);
    check('local unauthenticated [success]', r.text == 'local-no-key');
    check(
      'local unauthenticated [no auth header]',
      t.lastHeaders?.containsKey('Authorization') == false,
    );
  }

  // Cancellation must abort a hung request, not wait for its response.
  {
    final HangingFake t = HangingFake();
    final AiCancellationToken token = AiCancellationToken();
    final AiProviderClient client = AiProviderClient(
      config: baseConfig(),
      transport: t,
    );
    final Future<AiProviderResult> pending = client.completeChat(const [
      AiChatMessage(role: 'user', content: 'cancel me'),
    ], cancelToken: token);
    await Future<void>.delayed(Duration.zero);
    token.cancel();
    await checkThrows(
      'in-flight cancellation [aborts hung request]',
      AiProviderErrorKind.cancelled,
      () => pending.timeout(const Duration(seconds: 1)),
    );
    check('in-flight cancellation [transport socket cancelled]', t.cancelled);
  }

  // P-14 + P-10 sweep: no captured error text or debug string leaks the key.
  check(
    'P-10/P-14 [no key in any error text]',
    _allErrorText.every((String s) => !s.contains(fakeKey)),
  );
  check(
    'P-14 [tests used fake transports only]',
    _transportsUsed.isNotEmpty &&
        _transportsUsed.every(
          (AiHttpTransport t) =>
              t is ScriptedTransport ||
              t is ConcurrencyFake ||
              t is HangingFake,
        ),
  );

  print('passed=$_passed failed=$_failed');
  if (_failed > 0) {
    throw StateError('$_failed check(s) failed');
  }
}

class HangingFake implements AiHttpTransport {
  bool cancelled = false;

  HangingFake() {
    _transportsUsed.add(this);
  }

  @override
  void cancel() {
    cancelled = true;
  }

  @override
  Future<AiHttpRawResponse> postJson(
    Uri url, {
    required Map<String, String> headers,
    required String body,
    required Duration connectTimeout,
    required Duration receiveTimeout,
  }) => Completer<AiHttpRawResponse>().future;
}

/// Transport that routes concurrent calls by request content through gates,
/// proving call independence (P-12).
class ConcurrencyFake implements AiHttpTransport {
  final Map<String, Completer<AiHttpRawResponse>> gates;

  ConcurrencyFake(this.gates) {
    _transportsUsed.add(this);
  }

  @override
  void cancel() {}

  @override
  Future<AiHttpRawResponse> postJson(
    Uri url, {
    required Map<String, String> headers,
    required String body,
    required Duration connectTimeout,
    required Duration receiveTimeout,
  }) {
    for (final String key in gates.keys) {
      if (body.contains('"$key"')) return gates[key]!.future;
    }
    throw StateError('unexpected body: $body');
  }
}
