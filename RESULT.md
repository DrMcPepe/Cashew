# Cashew integration verification

Component fork PRs (upstream restricts new PR creation):
- #1 Locale parser: 27 real Flutter tests passed.
- #2 Wallet capture: 30 real Flutter tests passed, including a 5-second dedupe boundary test and later identical-purchase acceptance.
- #3 Provider foundation: 145 mocked checks passed.

This branch combines all three plus a test-only Flutter SDK compatibility commit.

## Final safety decisions
- Notification update dedupe lasts five seconds. Later possible duplicate purchases produce a user-confirmed draft rather than being silently discarded.
- Notification capture never silently writes a financial transaction.
- Provider transport supports active cancellation and explicit-local keyless inference; it is not an AI insights UI or legacy-Gemini integration.

## Limitations
- Pixel/Android notification behavior still requires an on-device test; process-death and expanded/grouped text delivery are not claimed.
- Provider secure-storage is an interface; UI wiring is follow-up scope.
- Existing archive dependency advisories remain separately documented.
