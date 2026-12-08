import crypto from "node:crypto";
import {
  decryptAesGcm,
  deriveSessionKey,
  encryptAesGcm,
  entitlementTranscript,
  type EncryptedBox,
  type EntitlementPayload,
  generateDonationKey,
  generateEphemeralP256,
  handshakeTranscript,
  hashDonationKey,
  maskDonationKey,
  normalizeDonationKey,
  safeEqualStrings,
  signP256Raw,
  verifyStripeWebhookSignature,
} from "./crypto.ts";
import { type CheckoutSessionRecord, type DonateStore, type DonationKeyRecord } from "./storage.ts";

export type DonateServiceConfig = {
  signingPrivateKey: crypto.KeyObject;
  keyPepper: string;
  publicBaseUrl: string;
  adminToken?: string;
  stripeSecretKey?: string;
  stripeWebhookSecret?: string;
  allowDemoCheckout: boolean;
  challengeTtlSeconds?: number;
  recheckIntervalSeconds?: number;
  maxDevicesPerKey?: number;
};

export class DonateHttpError extends Error {
  readonly status: number;
  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

export class DonateService {
  private readonly store: DonateStore;
  private readonly config: DonateServiceConfig;
  private readonly challengeTtl: number;
  private readonly recheckInterval: number;
  private readonly maxDevices: number;

  constructor(store: DonateStore, config: DonateServiceConfig) {
    this.store = store;
    this.config = config;
    this.challengeTtl = config.challengeTtlSeconds ?? 120;
    this.recheckInterval = config.recheckIntervalSeconds ?? 7 * 24 * 3600;
    this.maxDevices = config.maxDevicesPerKey ?? 3;
  }

  initKeyExchange(raw: unknown): {
    challengeId: string;
    serverEphemeralPubKey: string;
    serverNonce: string;
    expiresAt: number;
    handshakeSignature: string;
  } {
    const body = asRecord(raw);
    const clientEphemeralPubKey = requireString(body.clientEphemeralPubKey, "clientEphemeralPubKey", 64, 200);
    const deviceId = requireString(body.deviceId, "deviceId", 16, 128);
    const clientNonce = requireString(body.clientNonce, "clientNonce", 16, 64);

    const { ecdh, publicKeyX963B64u } = generateEphemeralP256();
    const challengeId = crypto.randomUUID();
    const serverNonce = crypto.randomBytes(16).toString("base64url");
    const expiresAt = nowSec() + this.challengeTtl;

    let sessionKey: Buffer;
    try {
      sessionKey = deriveSessionKey(ecdh, clientEphemeralPubKey, clientNonce, serverNonce);
    } catch {
      throw new DonateHttpError(400, "Invalid client ephemeral public key.");
    }

    const transcript = handshakeTranscript({
      challengeId,
      clientEphemeralPubKey,
      serverEphemeralPubKey: publicKeyX963B64u,
      clientNonce,
      serverNonce,
      expiresAt,
    });
    const handshakeSignature = signP256Raw(this.config.signingPrivateKey, transcript);

    this.store.putChallenge({
      challengeId,
      clientEphemeralPubKey,
      serverEphemeralPubKey: publicKeyX963B64u,
      sessionKey,
      deviceId,
      clientNonce,
      serverNonce,
      expiresAt,
      consumed: false,
    });

    return {
      challengeId,
      serverEphemeralPubKey: publicKeyX963B64u,
      serverNonce,
      expiresAt,
      handshakeSignature,
    };
  }

  activateLicense(raw: unknown): EncryptedBox {
    const { challenge, payload } = this.unwrapEncryptedRequest<{
      challengeId: string;
      key: string;
      deviceId: string;
      appVersion?: string;
    }>(raw);

    if (payload.deviceId !== challenge.deviceId) {
      throw new DonateHttpError(400, "Device mismatch.");
    }

    const normalized = normalizeDonationKey(String(payload.key ?? ""));
    const now = nowSec();
    if (!normalized.startsWith("FE-DONATE-") || normalized.length < 18) {
      return this.encryptedInvalidResponse(challenge.sessionKey, challenge.challengeId, payload.deviceId, now, "Invalid donation key format.");
    }

    const keyHash = hashDonationKey(normalized, this.config.keyPepper);
    const record = this.store.getKeyByHash(keyHash);
    if (!record) {
      return this.encryptedInvalidResponse(challenge.sessionKey, challenge.challengeId, payload.deviceId, now, "Donation key not found.");
    }
    if (record.status !== "active") {
      return this.encryptedInvalidResponse(challenge.sessionKey, challenge.challengeId, payload.deviceId, now, "This donation key has been revoked.");
    }

    const existing = record.devices.find((d) => d.deviceId === payload.deviceId);
    if (!existing) {
      if (record.devices.length >= record.maxDevices) {
        return this.encryptedInvalidResponse(
          challenge.sessionKey,
          challenge.challengeId,
          payload.deviceId,
          now,
          `This key is already active on ${record.maxDevices} Macs. Deactivate a device first.`
        );
      }
      record.devices.push({
        deviceId: payload.deviceId,
        activatedAt: now,
        lastSeenAt: now,
        appVersion: typeof payload.appVersion === "string" ? payload.appVersion.slice(0, 32) : undefined,
      });
    } else {
      existing.lastSeenAt = now;
      if (typeof payload.appVersion === "string") existing.appVersion = payload.appVersion.slice(0, 32);
    }
    this.store.saveKey(record);

    const entitlement: EntitlementPayload = {
      valid: true,
      keyId: record.keyPreview,
      tier: record.tier,
      deviceId: payload.deviceId,
      issuedAt: now,
      recheckAt: now + this.recheckInterval,
      nonce: crypto.randomBytes(12).toString("base64url"),
    };
    const entitlementSignature = signP256Raw(this.config.signingPrivateKey, entitlementTranscript(entitlement));

    return encryptAesGcm(challenge.sessionKey, `${challenge.challengeId}:resp`, {
      valid: true,
      message: "Thank you for supporting File Explorer! Reminders are now removed.",
      entitlement,
      entitlementSignature,
    });
  }

  deactivateLicense(raw: unknown): EncryptedBox {
    const { challenge, payload } = this.unwrapEncryptedRequest<{
      challengeId: string;
      key: string;
      deviceId: string;
    }>(raw);

    if (payload.deviceId !== challenge.deviceId) {
      throw new DonateHttpError(400, "Device mismatch.");
    }

    const normalized = normalizeDonationKey(String(payload.key ?? ""));
    const keyHash = hashDonationKey(normalized, this.config.keyPepper);
    const record = this.store.getKeyByHash(keyHash);
    let deactivated = false;
    if (record) {
      const before = record.devices.length;
      record.devices = record.devices.filter((d) => d.deviceId !== payload.deviceId);
      deactivated = record.devices.length < before;
      if (deactivated) this.store.saveKey(record);
    }

    return encryptAesGcm(challenge.sessionKey, `${challenge.challengeId}:resp`, {
      deactivated,
      remainingDevices: record?.devices.length ?? 0,
      message: deactivated ? "Key deactivated on this Mac." : "Device was not active on this key.",
    });
  }

  async createCheckoutSession(raw: unknown): Promise<{
    mode: "stripe" | "demo";
    sessionId: string;
    checkoutUrl: string;
    amountCents: number;
    currency: string;
  }> {
    const body = asRecord(raw);
    const amountCents = typeof body.amountCents === "number" ? Math.round(body.amountCents) : 500;
    const currency = typeof body.currency === "string" ? body.currency.trim().toLowerCase() : "usd";
    const email = typeof body.email === "string" ? body.email.trim().slice(0, 120) : undefined;

    if (!Number.isFinite(amountCents) || amountCents < 100 || amountCents > 100_000) {
      throw new DonateHttpError(400, "Donation amount must be between $1 and $1,000.");
    }
    if (!/^[a-z]{3}$/.test(currency)) {
      throw new DonateHttpError(400, "Invalid currency code.");
    }

    if (this.config.stripeSecretKey) {
      return this.createStripeCheckoutSession(amountCents, currency, email);
    }
    if (!this.config.allowDemoCheckout) {
      throw new DonateHttpError(503, "Payment processor is not configured.");
    }

    const sessionId = `demo_${crypto.randomUUID()}`;
    const session: CheckoutSessionRecord = {
      sessionId,
      amountCents,
      currency,
      status: "pending",
      email,
      keyClaimed: false,
      createdAt: nowSec(),
    };
    this.store.saveSession(session);
    return {
      mode: "demo",
      sessionId,
      checkoutUrl: `${this.config.publicBaseUrl}/donate?session_id=${encodeURIComponent(sessionId)}`,
      amountCents,
      currency,
    };
  }

  completeDemoCheckout(raw: unknown): { sessionId: string; key: string; keyPreview: string; tier: string } {
    if (!this.config.allowDemoCheckout) {
      throw new DonateHttpError(403, "Demo checkout is disabled.");
    }
    const body = asRecord(raw);
    const sessionId = requireString(body.sessionId, "sessionId", 8, 128);
    if (!sessionId.startsWith("demo_")) {
      throw new DonateHttpError(400, "Not a demo checkout session.");
    }
    const session = this.store.getSession(sessionId);
    if (!session) throw new DonateHttpError(404, "Checkout session not found.");
    return this.finalizeSession(session, true);
  }

  handleStripeWebhook(rawBody: string, sigHeader: string | undefined): { received: true; minted: boolean } {
    const secret = this.config.stripeWebhookSecret;
    if (!secret) throw new DonateHttpError(503, "Stripe webhook secret is not configured.");
    if (!verifyStripeWebhookSignature(rawBody, sigHeader, secret)) {
      throw new DonateHttpError(400, "Invalid Stripe signature.");
    }
    const event = JSON.parse(rawBody) as {
      type?: string;
      data?: {
        object?: {
          id?: string;
          amount_total?: number;
          currency?: string;
          customer_details?: { email?: string };
        };
      };
    };
    if (event.type !== "checkout.session.completed" || !event.data?.object?.id) {
      return { received: true, minted: false };
    }
    const obj = event.data.object;
    const existing = this.store.getSession(obj.id);
    const session: CheckoutSessionRecord = existing ?? {
      sessionId: obj.id,
      amountCents: obj.amount_total ?? 500,
      currency: (obj.currency ?? "usd").toLowerCase(),
      status: "pending",
      email: obj.customer_details?.email,
      keyClaimed: false,
      createdAt: nowSec(),
    };
    this.finalizeSession(session);
    return { received: true, minted: true };
  }

  claimDonationKey(raw: unknown): { status: string; key?: string; keyPreview?: string } {
    const body = asRecord(raw);
    const sessionId = requireString(body.sessionId, "sessionId", 6, 128);
    const session = this.store.getSession(sessionId);
    if (!session) throw new DonateHttpError(404, "Donation session not found.");
    if (session.status !== "completed" || !session.issuedKey) {
      return { status: session.status };
    }
    const key = session.issuedKey;
    const keyPreview = maskDonationKey(key);
    session.keyClaimed = true;
    session.issuedKey = undefined;
    this.store.saveSession(session);
    return { status: "completed", key, keyPreview };
  }

  getAdminStats(authHeader: string | undefined): ReturnType<DonateStore["stats"]> {
    if (!this.config.adminToken) {
      throw new DonateHttpError(503, "Admin token not configured.");
    }
    const token = authHeader?.startsWith("Bearer ") ? authHeader.slice(7).trim() : "";
    if (!token || !safeEqualStrings(token, this.config.adminToken)) {
      throw new DonateHttpError(401, "Unauthorized.");
    }
    return this.store.stats();
  }

  private finalizeSession(
    session: CheckoutSessionRecord,
    claimedImmediately = false
  ): { sessionId: string; key: string; keyPreview: string; tier: string } {
    if (session.status === "completed" && session.issuedKey) {
      return {
        sessionId: session.sessionId,
        key: session.issuedKey,
        keyPreview: maskDonationKey(session.issuedKey),
        tier: tierForAmount(session.amountCents),
      };
    }
    const key = generateDonationKey();
    const keyHash = hashDonationKey(key, this.config.keyPepper);
    const keyPreview = maskDonationKey(key);
    const tier = tierForAmount(session.amountCents);
    const now = nowSec();

    const record: DonationKeyRecord = {
      keyHash,
      keyPreview,
      amountCents: session.amountCents,
      currency: session.currency,
      tier,
      status: "active",
      maxDevices: this.maxDevices,
      devices: [],
      createdAt: now,
      sessionId: session.sessionId,
    };
    this.store.saveKey(record);

    session.status = "completed";
    session.completedAt = now;
    session.keyClaimed = claimedImmediately;
    session.issuedKey = claimedImmediately ? undefined : key;
    this.store.saveSession(session);
    return { sessionId: session.sessionId, key, keyPreview, tier };
  }

  private async createStripeCheckoutSession(
    amountCents: number,
    currency: string,
    email?: string
  ): Promise<{ mode: "stripe"; sessionId: string; checkoutUrl: string; amountCents: number; currency: string }> {
    const form = new URLSearchParams();
    form.set("mode", "payment");
    form.set("success_url", `${this.config.publicBaseUrl}/donate?session_id={CHECKOUT_SESSION_ID}`);
    form.set("cancel_url", `${this.config.publicBaseUrl}/donate?cancelled=1`);
    form.set("line_items[0][price_data][currency]", currency);
    form.set("line_items[0][price_data][unit_amount]", String(amountCents));
    form.set("line_items[0][price_data][product_data][name]", "File Explorer Supporter Key");
    form.set("line_items[0][quantity]", "1");
    if (email) form.set("customer_email", email);

    const res = await fetch("https://api.stripe.com/v1/checkout/sessions", {
      method: "POST",
      headers: {
        Authorization: `Bearer ${this.config.stripeSecretKey}`,
        "Content-Type": "application/x-www-form-urlencoded",
      },
      body: form.toString(),
    });
    if (!res.ok) {
      throw new DonateHttpError(502, "Failed to create Stripe checkout session.");
    }
    const data = (await res.json()) as { id: string; url: string };
    const session: CheckoutSessionRecord = {
      sessionId: data.id,
      amountCents,
      currency,
      status: "pending",
      email,
      keyClaimed: false,
      createdAt: nowSec(),
    };
    this.store.saveSession(session);
    return { mode: "stripe", sessionId: data.id, checkoutUrl: data.url, amountCents, currency };
  }

  private unwrapEncryptedRequest<T extends { challengeId: string }>(raw: unknown) {
    const body = asRecord(raw);
    const challengeId = requireString(body.challengeId, "challengeId", 10, 64);
    const iv = requireString(body.iv, "iv", 8, 64);
    const ciphertext = requireString(body.ciphertext, "ciphertext", 8, 16_384);
    const tag = requireString(body.tag, "tag", 8, 64);

    const challenge = this.store.consumeChallenge(challengeId, nowSec());
    if (!challenge) {
      throw new DonateHttpError(401, "Key exchange challenge expired or already used.");
    }
    let payload: T;
    try {
      payload = decryptAesGcm<T>(challenge.sessionKey, challengeId, { iv, ciphertext, tag });
    } catch {
      throw new DonateHttpError(400, "Failed to verify encrypted payload.");
    }
    if (payload.challengeId !== challengeId) {
      throw new DonateHttpError(400, "Challenge mismatch.");
    }
    return { challenge, payload };
  }

  private encryptedInvalidResponse(
    sessionKey: Buffer,
    challengeId: string,
    deviceId: string,
    now: number,
    message: string
  ): EncryptedBox {
    const entitlement: EntitlementPayload = {
      valid: false,
      keyId: "",
      tier: "",
      deviceId,
      issuedAt: now,
      recheckAt: now,
      nonce: crypto.randomBytes(12).toString("base64url"),
    };
    return encryptAesGcm(sessionKey, `${challengeId}:resp`, {
      valid: false,
      message,
      entitlement,
    });
  }
}

function tierForAmount(amountCents: number): string {
  if (amountCents >= 1500) return "patron";
  if (amountCents >= 500) return "supporter";
  return "coffee";
}

function nowSec(): number {
  return Math.floor(Date.now() / 1000);
}

function asRecord(val: unknown): Record<string, unknown> {
  if (!val || typeof val !== "object" || Array.isArray(val)) {
    throw new DonateHttpError(400, "Expected JSON object.");
  }
  return val as Record<string, unknown>;
}

function requireString(val: unknown, name: string, minLen: number, maxLen: number): string {
  if (typeof val !== "string") throw new DonateHttpError(400, `Missing ${name}.`);
  const s = val.trim();
  if (s.length < minLen || s.length > maxLen) throw new DonateHttpError(400, `Invalid ${name}.`);
  return s;
}
