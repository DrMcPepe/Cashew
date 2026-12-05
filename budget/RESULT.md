# Cashew integration verification

Branches combined here:
- `fix/locale-amount-parsing`
- `fix/wallet-notification-capture`
- `feat/openai-compatible-intelligence`
- `chore/flutter-test-compat` (test-only dependency resolution)

Upstream restricts new pull-request creation. Reviewable fork PRs:
- https://github.com/DrMcPepe/Cashew/pull/1 — locale parser, 27 real Flutter tests.
- https://github.com/DrMcPepe/Cashew/pull/2 — Wallet capture, 29 real Flutter tests.
- https://github.com/DrMcPepe/Cashew/pull/3 — provider foundation, 145 mocked checks.

## Individual verified behavior
- Locale-safe grouped/decimal amounts, NBSP, refunds, fail-closed malformed/multiple values, no stored-data migration.
- Live-posted notification capture with removal skipping, distinct-purchase dedupe, bounded/cleared PII, and user-confirmed drafts only.
- Optional OpenAI-compatible transport with HTTPS/local opt-in, timeouts, bounded retries, active cancellation, keyless local inference, and secure-storage contract.

## Limitations
- Pixel/Android notification behavior still requires an on-device test; process-death and expanded/grouped text delivery are not claimed.
- Provider is a transport foundation, not a receipt parser or legacy-Gemini integration.
- Existing archive dependency advisories are documented separately; no broad dependency upgrades are part of the feature lanes.

See combined-branch test and analyzer output below when appended by the coordinator.
