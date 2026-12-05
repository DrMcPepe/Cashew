// Local-only integration test for DartIoAiTransport.
// Binds 127.0.0.1 on an ephemeral port; no external network or real API keys.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../lib/struct/aiProviderClient.dart';
import '../lib/struct/aiProviderIoTransport.dart';

Future<void> main() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final seenAuth = <String?>[];
  final sub = server.listen((request) async {
    seenAuth.add(request.headers.value(HttpHeaders.authorizationHeader));
    final body = await utf8.decoder.bind(request).join();
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode({
      'choices': [
        {'message': {'role': 'assistant', 'content': 'local-${decoded['model']}'}}
      ]
    }));
    await request.response.close();
  });

  final client = AiProviderClient(
    config: AiProviderConfig(
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      apiKey: '',
      model: 'qwen-test',
      allowInsecureLocal: true,
    ),
    transport: DartIoAiTransport(),
  );
  final result = await client.completeChat(const [
    AiChatMessage(role: 'user', content: 'sanitized test, no financial data'),
  ]);
  if (result.text != 'local-qwen-test') {
    throw StateError('unexpected local response: ${result.text}');
  }
  if (seenAuth.length != 1 || seenAuth.single != null) {
    throw StateError('unexpected auth headers: $seenAuth');
  }
  await sub.cancel();
  await server.close(force: true);
  print('DartIoAiTransport localhost integration: PASS (no auth header)');
}
