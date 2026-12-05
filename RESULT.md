# Provider lane — RESULT

Worktree: `/home/santi/Work/cashew-pr/provider`,
branch `feat/openai-compatible-intelligence`.
Commit: `9104e844` "Add opt-in OpenAI-compatible provider foundation with mocked tests"
(3 files, +1360, purely additive — no existing file touched).

## Verdict

Built the small, self-contained, opt-in OpenAI-compatible provider MODULE
plus mocked tests, per the expanded instruction. No broad AI insight engine,
no prompt building, no receipt parsing, no background calls, no settings UI.
The module pretends no Gemini/Intelligence integration: exactly one provider
type exists and there is no fallback logic of any kind.

## What was added (committed)

- `budget/lib/struct/aiProviderClient.dart` — pure-Dart foundation, only
  `dart:async`/`dart:convert` imports (no `dart:io`, no packages, web-safe):
  `AiProviderConfig` (baseUrl/apiKey/model, `allowInsecureLocal: false`
  default, 30s connect / 60s receive timeouts, `maxRetries: 2`,
  `maxRetryDelay: 5s`), `normalizeCompletionsUri` (deterministic endpoint
  join), `isLoopbackOrPrivateHost`, `AiProviderError` (11 typed kinds, key
  never in message), `AiChatMessage`/`AiProviderResult`,
  `AiCancellationToken` (last-wins), `AiKeyStore` (secure-storage contract),
  `AiHttpTransport` (seam) + `AiProviderClient.completeChat` (validation,
  bearer POST `{model, messages}`, 401/403→auth no-retry, 429/5xx→bounded
  retry with clamped `Retry-After`, timeout/cancel mapping, strict
  choices[0].message.content parsing, empty content→failure).
- `budget/lib/struct/aiProviderIoTransport.dart` — `dart:io` production
  transport, split into its own file so the client never pulls `dart:io`
  into web builds. Intentionally uncovered by unit tests (real sockets).
- `budget/test/aiProviderClient_test.dart` — dependency-free mocked suite
  (relative import only; no `flutter_test` import): 140 checks, all passing.

## Security-review compliance (review-security.md HIGH-3, MEDIUM-1, LOW-2)

- Opt-in only: blank baseUrl/key/model → `invalidConfig`, zero requests.
- HTTPS by default; loopback/LAN `http://` only with explicit
  `allowInsecureLocal`; public plain-http always refused; userinfo/query/
  fragment stripped; 401/403 never retried; key absent from all error
  strings (swept in tests); `toString` redacted; `withoutKey()` provided.
- `AiKeyStore` contract forbids SharedPreferences/`userSettings` (logged,
  cloud-synced, backed up) and mandates platform secure storage; the
  client itself never persists anything, so there is nothing to sync.
- Timeouts on connect+receive, cancellation token wired pre-request /
  post-response / between retries, stateless across concurrent calls.
- Fixture acceptance set P-01…P-04, P-07…P-10, P-14 fully covered, plus
  P-05/P-06 (bounded-retry pins), P-11 (empty content), P-12 (concurrency),
  P-13 (non-OpenAI shape pinned as unsupported, deterministic join, no crash).

## What was NOT done (deliberately)

- Settings UI / preference keys / sync-exclusion wiring: not coherent in
  this slice — it needs the secure-storage plugin (new dep) and
  translation keys, and storing the key in `userSettings` would violate
  MEDIUM-1. Integration guidance: add `flutter_secure_storage`, implement
  `AiKeyStore`, keep the key out of `syncClient`/backups, add an explicit
  opt-in screen (endpoint + obscured key + model + local-HTTP toggle),
  each AI call user-initiated with minimum payload.
- No prompt/receipt-parsing layer; the client sends exactly what callers pass.
- `pubspec.yaml` untouched (no new deps).

## Verification (exact)

- `flutter pub get` → FAILS, pre-existing and unrelated (reported, not
  hidden): `easy_localization` needs `intl ^0.20.3`, app pins `intl
  ^0.18.1`. Therefore the suite is dependency-free by design and runs on
  plain `dart`, and `DartIoAiTransport` is isolated from it.
- `dart analyze <3 files>` → `No issues found!`
- `dart budget/test/aiProviderClient_test.dart` → **passed=145 failed=0**
  (exit 0). Includes explicit-local unauthenticated OpenAI-compatible servers
  with no Authorization header, and a hung-request test proving in-flight
  cancellation calls `transport.cancel()` instead of waiting for a response.
  Production `DartIoAiTransport.cancel()` force-closes the active HttpClient.
  scheme rejected by `Uri.tryParse` (added RFC-3986 scheme lowercasing)
  and `Uri.isAbsolute == false` for userinfo URLs (validate scheme+host
  directly); formatting via `dart format` applied. Coordinator review added
  the local-keyless and active-cancellation behavior plus five checks.
- `git status` after commit: clean except untracked `RESULT.md` (this file).
- No subagents, no pushes, no PRs/issues, no live network inference, no
  real sockets in tests (fake transports only; registry-asserted).
