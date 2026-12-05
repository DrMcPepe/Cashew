# Cashew integration verification

Combined branches: locale amount parsing, Wallet notification capture, OpenAI-compatible provider foundation, and the separate Flutter test-compatibility commit.

Fork PRs (upstream restricts new pull-request creation):
- https://github.com/DrMcPepe/Cashew/pull/1 — locale parser, 27 real Flutter tests.
- https://github.com/DrMcPepe/Cashew/pull/2 — Wallet capture, 29 real Flutter tests.
- https://github.com/DrMcPepe/Cashew/pull/3 — provider foundation, 145 mocked checks.

## Verified behavior
- Locale-safe grouped/decimal amounts, NBSP, refunds, fail-closed malformed/multiple values, no stored-data migration.
- Live-posted notification capture with removal skipping, distinct-purchase dedupe, bounded/cleared PII, and user-confirmed drafts only.
- Optional OpenAI-compatible transport with HTTPS/local opt-in, timeouts, bounded retries, active cancellation, keyless local inference, and secure-storage contract.

## Limitations
- Pixel/Android notification behavior still requires an on-device test; process-death and expanded/grouped text delivery are not claimed.
- Provider is a transport foundation, not a receipt parser or legacy-Gemini integration.
- Existing archive dependency advisories are documented separately; no broad dependency upgrades are part of the feature lanes.
