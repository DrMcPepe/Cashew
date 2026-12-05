// OpenAI-compatible provider foundation for Cashew.
//
// Self-contained, opt-in, pure-Dart client for an OpenAI-style
// `POST {baseUrl}/chat/completions` endpoint. It is a transport and
// validation layer only: it sends exactly the messages the caller passes
// and returns the assistant text. It contains no insight engine, no prompt
// building, no background sync, and no fallback to any other provider
// (there is no Gemini/Intelligence integration in this codebase).
//
// Privacy and security contract (see review-security.md HIGH-3, MEDIUM-1):
// - Opt-in only. A missing/blank base URL, API key, or model is a
//   validation error and no request is attempted.
// - HTTPS by default. `http://` loopback/LAN endpoints are refused unless
//   the caller explicitly sets `allowInsecureLocal: true`, and public
//   `http://` hosts are always refused.
// - The API key must be kept in platform secure storage (e.g.
//   flutter_secure_storage), never in SharedPreferences `userSettings`
//   (which is logged, cloud-synced, and backed up). The client itself never
//   persists anything; see [AiKeyStore].
// - The key never appears in logs, error strings, or exception messages.
// - Financial data only ever leaves the device when the caller explicitly
//   puts it into `messages` for a user-initiated action. This file performs
//   no background calls on its own.
//
// This file depends only on Dart SDK libraries `dart:async` and
// `dart:convert` (no `dart:io`, no packages) so it stays dependency-free,
// web-safe, and unit-testable with a fake [AiHttpTransport]. The `dart:io`
// production transport lives in `aiProviderIoTransport.dart` so this file
// never pulls `dart:io` into web builds. No live network calls are made by
// the tests.

import 'dart:async';
import 'dart:convert';

/// Typed failure modes for the provider client.
///
/// No variant carries the API key; [AiProviderError.toString] is safe to log.
enum AiProviderErrorKind {
  /// Configuration problem: missing base URL / key / model, empty messages,
  /// or a malformed base URL. No request was attempted.
  invalidConfig,

  /// The endpoint requires `http://` without the explicit local opt-in, or
  /// is a public plain-http host. No request was attempted.
  insecureEndpoint,

  /// Connect or receive timeout elapsed.
  timeout,

  /// Cancelled via [AiCancellationToken] before completion.
  cancelled,

  /// HTTP 401/403. Never retried, key never logged.
  unauthorized,

  /// HTTP 429 after the bounded retry budget was exhausted.
  rateLimited,

  /// HTTP 400/422 or other client errors. Never retried.
  badRequest,

  /// HTTP 5xx (or unexpected status) after the retry budget was exhausted.
  server,

  /// Transport-level failure (DNS, connection refused, TLS, ...).
  network,

  /// HTTP 200 with a body that is not the expected chat-completions shape.
  invalidResponse,

  /// HTTP 200 with an empty-string assistant message. Treated as failure:
  /// nothing is cached and the UI must show an error state.
  emptyResponse,
}

/// Error thrown by [AiProviderClient]. Never contains the API key.
class AiProviderError implements Exception {
  final AiProviderErrorKind kind;
  final String message;

  const AiProviderError(this.kind, this.message);

  @override
  String toString() => 'AiProviderError($kind): $message';
}

/// A single chat message. The client sends exactly these through.
class AiChatMessage {
  final String role;
  final String content;

  const AiChatMessage({required this.role, required this.content});

  Map<String, dynamic> toJson() => {'role': role, 'content': content};
}

/// Successful completion: the assistant text. Nothing else is cached.
class AiProviderResult {
  final String text;

  const AiProviderResult(this.text);
}

/// Cooperative cancellation for in-flight completions.
///
/// Check before the request and between retries; cancelling yields an
/// [AiProviderErrorKind.cancelled] error and no further attempts. Callers
/// should cancel the previous token when the provider is switched or its
/// settings change (last-wins), so no stale callback completes afterwards.
class AiCancellationToken {
  bool _cancelled = false;
  Future<void>? _cancelledFuture;
  void Function()? _notify;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _notify?.call();
  }

  /// Completes when cancellation is requested, allowing transports to abort.
  Future<void> get whenCancelled {
    if (_cancelled) return Future<void>.value();
    return _cancelledFuture ??= () {
      final completer = Completer<void>();
      _notify = () {
        if (!completer.isCompleted) completer.complete();
      };
      return completer.future.whenComplete(() => _notify = null);
    }();
  }
}

/// Secure-storage contract for the provider API key.
///
/// Production wiring MUST use platform secure storage (e.g. the
/// `flutter_secure_storage` plugin). It MUST NOT use SharedPreferences
/// `userSettings`, which is printed to logs, synced to the cloud, and
/// included in backups. Keys must also be excluded from error strings,
/// crash reports, and exported files, and must be revocable/rotatable by
/// deleting here.
abstract class AiKeyStore {
  Future<void> writeKey(String key);
  Future<String?> readKey();
  Future<void> deleteKey();
}

/// Raw HTTP response used by [AiHttpTransport]. Header names are lowercase.
class AiHttpRawResponse {
  final int statusCode;
  final Map<String, String> headers;
  final String body;

  const AiHttpRawResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
  });
}

/// Transport seam. Tests inject a fake; production uses the `dart:io`
/// transport in `aiProviderIoTransport.dart` (kept in a separate file so
/// this client stays web-safe). Implementations must throw [TimeoutException]
/// on timeout so the client can map it to [AiProviderErrorKind.timeout].
abstract class AiHttpTransport {
  /// Cancels the underlying socket/request where supported.
  void cancel() {}

  Future<AiHttpRawResponse> postJson(
    Uri url, {
    required Map<String, String> headers,
    required String body,
    required Duration connectTimeout,
    required Duration receiveTimeout,
  });
}

/// Immutable provider configuration. Disabled/blank means inert.
class AiProviderConfig {
  /// Base URL of an OpenAI-compatible API, e.g. `https://api.example.com/v1`.
  /// Blank means the provider is not configured (requests are rejected).
  final String baseUrl;

  /// API key. Held in memory only; persist via [AiKeyStore], never in
  /// app settings. Never logged (see [toString]).
  final String apiKey;

  /// Model name sent verbatim as the request `model` field.
  final String model;

  /// Explicit opt-in allowing `http://` loopback/LAN endpoints (local
  /// inference such as Ollama). Default false. Public plain-http hosts are
  /// refused regardless.
  final bool allowInsecureLocal;

  final Duration connectTimeout;
  final Duration receiveTimeout;

  /// Retries for HTTP 429 and 5xx (total attempts = 1 + [maxRetries]).
  final int maxRetries;

  /// Upper bound for a single retry delay (caps `Retry-After`).
  final Duration maxRetryDelay;

  const AiProviderConfig({
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.allowInsecureLocal = false,
    this.connectTimeout = const Duration(seconds: 30),
    this.receiveTimeout = const Duration(seconds: 60),
    this.maxRetries = 2,
    this.maxRetryDelay = const Duration(seconds: 5),
  });

  /// Copy without the key, for any context that must not hold secrets.
  AiProviderConfig withoutKey() => AiProviderConfig(
    baseUrl: baseUrl,
    apiKey: '',
    model: model,
    allowInsecureLocal: allowInsecureLocal,
    connectTimeout: connectTimeout,
    receiveTimeout: receiveTimeout,
    maxRetries: maxRetries,
    maxRetryDelay: maxRetryDelay,
  );

  /// Key is redacted; safe to log.
  @override
  String toString() =>
      'AiProviderConfig(baseUrl: $baseUrl, apiKey: ***, model: $model, '
      'allowInsecureLocal: $allowInsecureLocal)';
}

/// True for hosts that must only be contacted over plain HTTP with the
/// explicit [AiProviderConfig.allowInsecureLocal] opt-in.
bool isLoopbackOrPrivateHost(String host) {
  final String h = host.toLowerCase();
  if (h == 'localhost' || h == '::1' || h.endsWith('.localhost')) {
    return true;
  }
  if (h.startsWith('fe80:') || h == '::ffff:127.0.0.1') {
    return true;
  }
  final List<String> parts = h.split('.');
  if (parts.length == 4) {
    final List<int?> octets = parts.map(int.tryParse).toList();
    if (octets.every((int? o) => o != null && o >= 0 && o <= 255)) {
      final List<int> o = octets.cast<int>();
      if (o[0] == 127 || o[0] == 10) return true;
      if (o[0] == 192 && o[1] == 168) return true;
      if (o[0] == 172 && o[1] >= 16 && o[1] <= 31) return true;
      if (o[0] == 169 && o[1] == 254) return true;
      if (o.every((int v) => v == 0)) return true;
    }
  }
  return false;
}

/// Normalizes a configured base URL to the exact
/// `{base}/chat/completions` endpoint URI.
///
/// Rules (pinned, deterministic):
/// - Surrounding whitespace is trimmed; empty is an [AiProviderError].
/// - Must be an absolute `http(s)` URL with a host; userinfo, query, and
///   fragment are stripped (credentials never belong in the URL).
/// - A trailing `/chat/completions` suffix (case-insensitive) is kept, not
///   doubled; an empty path — or exactly `/v1` in any case — defaults to
///   `/v1`; otherwise `/chat/completions` is appended with the path's own
///   case preserved.
///   Non-OpenAI API shapes (e.g. `.../v1beta` RPC-style paths) are NOT
///   specially handled and are therefore unsupported: the deterministic join
///   applies and the server error surfaces without crashing.
Uri normalizeCompletionsUri(String rawBaseUrl) {
  final String trimmed = rawBaseUrl.trim();
  if (trimmed.isEmpty) {
    throw const AiProviderError(
      AiProviderErrorKind.invalidConfig,
      'baseUrl is missing',
    );
  }
  final Uri? parsed = Uri.tryParse(_withLowercaseScheme(trimmed));
  // Note: `Uri.isAbsolute` is not used here — Dart reports `false` for some
  // valid absolute URIs (e.g. ones carrying userinfo, which we strip below),
  // so scheme + host are checked directly.
  if (parsed == null ||
      (parsed.scheme.toLowerCase() != 'http' &&
          parsed.scheme.toLowerCase() != 'https') ||
      parsed.host.isEmpty) {
    throw const AiProviderError(
      AiProviderErrorKind.invalidConfig,
      'baseUrl is not a valid http(s) URL',
    );
  }
  String path = parsed.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  if (path.isEmpty || path.toLowerCase() == '/v1') {
    path = '/v1';
  }
  if (!path.toLowerCase().endsWith('/chat/completions')) {
    path = '$path/chat/completions';
  }
  return Uri(
    scheme: parsed.scheme.toLowerCase(),
    host: parsed.host.toLowerCase(),
    port: parsed.hasPort ? parsed.port : null,
    path: path,
  );
}

/// Lowercase the scheme prefix (`HTTPS://…` → `https://…`). Schemes are
/// case-insensitive per RFC 3986, but Dart's [Uri.tryParse] only accepts a
/// lowercase scheme, so this runs before parsing. Returns [input] unchanged
/// when there is no scheme-like prefix.
String _withLowercaseScheme(String input) {
  final int colon = input.indexOf(':');
  if (colon <= 0) return input;
  final String candidate = input.substring(0, colon);
  if (candidate.contains(RegExp(r'[/ ?#]'))) return input;
  if (!RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*$').hasMatch(candidate)) return input;
  return candidate.toLowerCase() + input.substring(colon);
}

void _throwIfInsecure(Uri uri, bool allowInsecureLocal) {
  if (uri.scheme == 'https') return;
  final String host = uri.host.toLowerCase();
  if (allowInsecureLocal && isLoopbackOrPrivateHost(host)) return;
  throw const AiProviderError(
    AiProviderErrorKind.insecureEndpoint,
    'refusing plain-http endpoint without the explicit local opt-in '
    '(https required; http allowed only for loopback/LAN hosts with '
    'allowInsecureLocal)',
  );
}

Duration _retryDelayFor(Map<String, String> headers, Duration maxRetryDelay) {
  const Duration fallback = Duration(seconds: 1);
  final String? raw = headers['retry-after'];
  final int? seconds = raw == null ? null : int.tryParse(raw.trim());
  if (seconds == null) {
    return fallback <= maxRetryDelay ? fallback : maxRetryDelay;
  }
  final Duration parsed = Duration(seconds: seconds < 0 ? 0 : seconds);
  return parsed <= maxRetryDelay ? parsed : maxRetryDelay;
}

String _truncate(String value, int maxLength) =>
    value.length <= maxLength ? value : value.substring(0, maxLength);

/// Minimal opt-in OpenAI-compatible chat-completions client.
///
/// Stateless across calls: concurrent [completeChat] invocations never share
/// mutable state, so interleaved writes are impossible by construction.
/// Last-wins behavior across provider switches is the caller's job via
/// [AiCancellationToken]. There is exactly one provider and no fallback.
class AiProviderClient {
  final AiProviderConfig config;
  final AiHttpTransport transport;
  final Future<void> Function(Duration delay) sleeper;

  AiProviderClient({
    required this.config,
    required this.transport,
    Future<void> Function(Duration delay)? sleeper,
  }) : sleeper = sleeper ?? ((Duration d) => Future<void>.delayed(d));

  /// Sends [messages] and returns the assistant text.
  ///
  /// Throws [AiProviderError] on any failure. Never throws with the API key
  /// in the message, and never retries 401/403/400-class errors.
  Future<AiProviderResult> completeChat(
    List<AiChatMessage> messages, {
    AiCancellationToken? cancelToken,
  }) async {
    final Uri url = normalizeCompletionsUri(config.baseUrl);
    _throwIfInsecure(url, config.allowInsecureLocal);
    // Local OpenAI-compatible servers commonly have no authentication. They
    // require the same explicit local opt-in as plain HTTP; HTTPS still
    // requires a credential. No placeholder secret is sent.
    final bool unauthenticatedLocal =
        isLoopbackOrPrivateHost(url.host) && config.allowInsecureLocal;
    if (config.baseUrl.trim().isEmpty) {
      throw const AiProviderError(
        AiProviderErrorKind.invalidConfig,
        'baseUrl is missing',
      );
    }
    if (config.apiKey.trim().isEmpty && !unauthenticatedLocal) {
      throw const AiProviderError(
        AiProviderErrorKind.invalidConfig,
        'apiKey is missing',
      );
    }
    if (config.model.trim().isEmpty) {
      throw const AiProviderError(
        AiProviderErrorKind.invalidConfig,
        'model is missing',
      );
    }
    if (messages.isEmpty) {
      throw const AiProviderError(
        AiProviderErrorKind.invalidConfig,
        'messages is empty',
      );
    }
    for (int i = 0; i < messages.length; i++) {
      if (messages[i].role.trim().isEmpty ||
          messages[i].content.trim().isEmpty) {
        throw AiProviderError(
          AiProviderErrorKind.invalidConfig,
          'messages[$i] has an empty role or content',
        );
      }
    }

    void throwIfCancelled() {
      if (cancelToken != null && cancelToken.isCancelled) {
        throw const AiProviderError(
          AiProviderErrorKind.cancelled,
          'request was cancelled',
        );
      }
    }

    throwIfCancelled();

    final String body = jsonEncode({
      'model': config.model,
      'messages': messages.map((AiChatMessage m) => m.toJson()).toList(),
    });
    final Map<String, String> headers = {
      'Content-Type': 'application/json',
      if (config.apiKey.trim().isNotEmpty)
        'Authorization': 'Bearer ${config.apiKey}',
    };

    final int maxAttempts = config.maxRetries < 0 ? 1 : 1 + config.maxRetries;
    AiProviderError? lastError;
    for (int attempt = 0; attempt < maxAttempts; attempt++) {
      throwIfCancelled();
      AiHttpRawResponse response;
      try {
        final request = transport.postJson(
          url,
          headers: headers,
          body: body,
          connectTimeout: config.connectTimeout,
          receiveTimeout: config.receiveTimeout,
        );
        if (cancelToken == null) {
          response = await request;
        } else {
          response = await Future.any<AiHttpRawResponse>([
            request,
            cancelToken.whenCancelled.then((_) {
              transport.cancel();
              throw const AiProviderError(
                AiProviderErrorKind.cancelled,
                'request was cancelled',
              );
            }),
          ]);
          // The losing future must not become an unhandled async error.
          request.ignore();
          cancelToken.whenCancelled.ignore();
        }
      } on TimeoutException {
        throw const AiProviderError(
          AiProviderErrorKind.timeout,
          'request timed out',
        );
      } on AiProviderError {
        rethrow;
      } catch (e) {
        // Transport failure (DNS, refused, TLS, ...). The key is only ever
        // sent in the Authorization header, which never appears in
        // exception text, so including the transport message is safe.
        throw AiProviderError(
          AiProviderErrorKind.network,
          'transport failure: ${_truncate(e.toString(), 300)}',
        );
      }
      throwIfCancelled();

      final int status = response.statusCode;
      if (status == 200) {
        return _parseSuccess(response.body);
      }
      if (status == 401 || status == 403) {
        throw const AiProviderError(
          AiProviderErrorKind.unauthorized,
          'request rejected (401/403): check the API key',
        );
      }
      if (status == 429 || (status >= 500 && status <= 599)) {
        lastError = AiProviderError(
          status == 429
              ? AiProviderErrorKind.rateLimited
              : AiProviderErrorKind.server,
          status == 429
              ? 'rate limited (429${response.headers.containsKey('retry-after') ? ', retry-after ${response.headers['retry-after']}' : ''})'
              : 'server error ($status): ${_truncate(response.body.trim(), 300)}',
        );
        if (attempt + 1 < maxAttempts) {
          await sleeper(_retryDelayFor(response.headers, config.maxRetryDelay));
          continue;
        }
        throw lastError;
      }
      throw AiProviderError(
        AiProviderErrorKind.badRequest,
        'request failed ($status): ${_truncate(response.body.trim(), 300)}',
      );
    }
    // Unreachable: the loop always returns or throws.
    throw lastError ??
        const AiProviderError(
          AiProviderErrorKind.network,
          'request failed without a response',
        );
  }

  AiProviderResult _parseSuccess(String responseBody) {
    dynamic decoded;
    try {
      decoded = jsonDecode(responseBody);
    } catch (_) {
      throw const AiProviderError(
        AiProviderErrorKind.invalidResponse,
        'response is not valid JSON',
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw const AiProviderError(
        AiProviderErrorKind.invalidResponse,
        'response JSON is not an object',
      );
    }
    final dynamic choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) {
      throw const AiProviderError(
        AiProviderErrorKind.invalidResponse,
        'response has no choices',
      );
    }
    final dynamic first = choices[0];
    if (first is! Map<String, dynamic>) {
      throw const AiProviderError(
        AiProviderErrorKind.invalidResponse,
        'response choice has an unexpected shape',
      );
    }
    final dynamic message = first['message'];
    if (message is! Map<String, dynamic>) {
      throw const AiProviderError(
        AiProviderErrorKind.invalidResponse,
        'response choice has no message',
      );
    }
    final dynamic content = message['content'];
    if (content == null) {
      throw const AiProviderError(
        AiProviderErrorKind.invalidResponse,
        'response message has null content',
      );
    }
    if (content is! String) {
      throw const AiProviderError(
        AiProviderErrorKind.invalidResponse,
        'response message content is not text',
      );
    }
    if (content.isEmpty) {
      throw const AiProviderError(
        AiProviderErrorKind.emptyResponse,
        'response message content is empty',
      );
    }
    return AiProviderResult(content);
  }
}
