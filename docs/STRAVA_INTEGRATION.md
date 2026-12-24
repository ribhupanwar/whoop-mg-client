# Direct Strava Integration Architecture

## Verified Strava API v3 OAuth Constraint

As documented at https://developers.strava.com/docs/authentication/, Strava API v3 **does not support secret-free PKCE** on `POST https://www.strava.com/oauth/token` (or `grant_type=refresh_token`). Strava strictly requires `client_id` and `client_secret` on token exchange and token refresh.

STRAP **never embeds a shared `client_secret`** and **introduces no default/unauthorized cloud dependency**.

## Supported Zero-Embedded-Secret Modes

1. **Mode A — Personal Strava API App (Direct On-Device)**
   - The owner creates their own personal API application at `https://www.strava.com/settings/api`.
   - Both the owner's `client_id` and `client_secret` are entered on-device and stored strictly in iOS/watchOS **Keychain** (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
   - Direct requests to `www.strava.com` without `client_secret` fail closed with `StravaOAuthError.missingClientSecretOrBroker`.

2. **Mode B — Optional Owner-Hosted HTTPS Token-Exchange Broker**
   - The owner may optionally supply their own `https://` token-exchange/refresh endpoint URL (`tokenEndpointURL`) — STRAP ships no default broker URL.
   - In broker mode, `client_secret` is omitted from the device entirely. The app sends `code`, PKCE `code_verifier` (`S256` defense-in-depth on the client↔broker hop), `client_id`, and `redirect_uri` over HTTPS to the owner's broker, which attaches the secret server-side and returns Strava's standard token JSON.
   - Non-HTTPS broker URLs are rejected (`StravaOAuthError.insecureBrokerURL`), except `http://localhost` / `http://127.0.0.1` for local mock testing.

## Safety & Deduplication Guarantees

- Canonical workout IDs across iPhone, Apple Watch, and MG band sessions (`run-<uuid>`, `session-<uuid>`, `band-<start>-<end>`).
- Cross-device receipt sync via `WatchRunLink` (`transferUserInfo` `"strava_receipt"`) plus external HealthKit / `RecordedRunHealthRelay` overlap suppression.
- Local Apple Watch save (`savedToHealthKit == true` on `.watchRun`) does not suppress direct Strava upload unless an external HealthKit workout or active relay owns that window.
- Athlete-scoped ledger isolation (`switchAccount(to:)` archives/restores per-athlete ledgers without discarding pending queued workouts).
- Permanent failure of one workout never discards its file or starves subsequent valid queued workouts.
- Real Strava account authorization and live upload verification remain pending macOS Xcode build and physical iPhone / Apple Watch / Strava account testing.
- Unsigned simulator OAuth/queue tests use an explicitly injected synthetic credential store, never the real app Keychain. Save, reload, revocation, refresh, and rejected storage are tested without weakening production Keychain access. Real Keychain persistence and revocation must still be validated on a signed physical installation.
