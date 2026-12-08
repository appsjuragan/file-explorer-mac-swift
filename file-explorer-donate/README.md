# File Explorer Donate Backend (Bun)

Secured key-exchange and donation key validation backend for the `file-explorer-donate` branch of File Explorer, powered by **Bun** and **Docker Compose**.

## Security Architecture (Authenticated Key Exchange)

Donation keys are never validated offline in the app. Every activation/re-validation runs a two-step authenticated cryptographic handshake using **P-256 ECDH + HKDF-SHA256 + AES-256-GCM + ECDSA P-256**:

1. **Key Exchange Init (`POST /api/v1/exchange/init`)**
   - The macOS client generates an ephemeral `P256.KeyAgreement` keypair (`clientEphemeralPubKey`) and 16-byte `clientNonce`, sending them with its `deviceId`.
   - The backend generates its own ephemeral P-256 ECDH keypair (`serverEphemeralPubKey`), `serverNonce`, and single-use `challengeId` (120s TTL), derives the 32-byte `sessionKey` via `HKDF-SHA256`, and signs the full handshake transcript with its root **ECDSA P-256** private key (`DONATE_SIGNING_PRIVATE_KEY`).
   - The macOS client verifies `handshakeSignature` against the pinned root public key embedded in the app before deriving the same `sessionKey`.

2. **Encrypted Activation / Validation (`POST /api/v1/license/activate`)**
   - The client encrypts `{ challengeId, key, deviceId, appVersion }` using **AES-256-GCM** (`sessionKey`, AAD = `challengeId`).
   - The backend consumes `challengeId` once (preventing replays), decrypts the request, looks up the HMAC-hashed donation key, binds up to `maxDevices` (default `3`) Macs, and returns an AES-256-GCM encrypted response containing a signed `EntitlementPayload` (`entitlementSignature` signed by the root ECDSA P-256 key).
   - The macOS client decrypts the response, verifies `entitlementSignature` against the pinned public key, and verifies `deviceId` matches. Unsigned or tampered local state is rejected.

## Running with Bun

Requires [Bun](https://bun.sh) 1.x (zero external dependencies required):

```bash
cd file-explorer-donate
bun test      # run cryptographic handshake, donation flow, and HTTP tests
bun start     # start server on http://127.0.0.1:8787
```

## Running with Docker Compose

```bash
cd file-explorer-donate
docker compose up -d --build
```

Data is persisted in the `donate_data` Docker volume at `/app/data/donate-store.json`.

Open `http://127.0.0.1:8787/donate` in a browser (or click **Donate** inside File Explorer) to complete a checkout and generate a `FE-DONATE-XXXX-XXXX-XXXX-XXXX` key.

## Production Deployment

1. Generate a production ECDSA P-256 root keypair:
   ```bash
   bun run keygen
   ```
2. Set `DONATE_SIGNING_PRIVATE_KEY`, `DONATE_KEY_PEPPER`, `ADMIN_TOKEN`, `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET`, `ALLOW_DEMO_CHECKOUT=0`, and `PUBLIC_BASE_URL` in `.env` or your environment.
3. Update `defaultPinnedPublicKeyBase64` in `Sources/FileExplorer/Services/DonationService.swift` and `defaultEndpoint` (or override at runtime with `FE_DONATE_URL`).

## Endpoints

| Method | Path | Purpose |
| --- | --- | --- |
| `GET` | `/health` | Health check |
| `GET` | `/donate` | Donation checkout & key claim page |
| `POST` | `/api/v1/donations/checkout` | Create Stripe or demo checkout session |
| `POST` | `/api/v1/donations/demo-complete` | Complete demo checkout (when `ALLOW_DEMO_CHECKOUT=1`) |
| `POST` | `/api/v1/donations/claim` | Claim minted donation key for a completed session |
| `POST` | `/api/v1/donations/webhook` | Stripe `checkout.session.completed` webhook |
| `POST` | `/api/v1/exchange/init` | Step 1: Authenticated ECDH P-256 key exchange |
| `POST` | `/api/v1/license/activate` | Step 2: Encrypted key validation & signed entitlement |
| `POST` | `/api/v1/license/deactivate` | Step 2: Encrypted device deactivation |
| `GET` | `/api/v1/admin/stats` | Bearer-guarded donation/activation stats |
