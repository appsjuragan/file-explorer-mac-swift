import { afterEach, describe, expect, test } from "bun:test";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  decryptAesGcm,
  encryptAesGcm,
  entitlementTranscript,
  type EntitlementPayload,
  exportPublicKeyX963Base64,
  fromBase64Url,
  handshakeTranscript,
  hashDonationKey,
  importX963P256PublicKey,
  toBase64Url,
  verifyP256Raw,
} from "../src/crypto.ts";
import { startDonateServer } from "../src/server.ts";
import { DonateHttpError, DonateService } from "../src/service.ts";
import { DonateStore } from "../src/storage.ts";

const tempDirs: string[] = [];

function makeTempDir(): string {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "fe-donate-bun-test-"));
  tempDirs.push(dir);
  return dir;
}

afterEach(() => {
  while (tempDirs.length > 0) {
    const dir = tempDirs.pop()!;
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

function setup(overrides: { maxDevicesPerKey?: number; challengeTtlSeconds?: number; allowDemoCheckout?: boolean; stripeWebhookSecret?: string } = {}) {
  const { publicKey, privateKey } = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
  const pinnedPubX963 = exportPublicKeyX963Base64(publicKey);
  const pinnedPubKey = importX963P256PublicKey(pinnedPubX963);
  const dir = makeTempDir();
  const storePath = path.join(dir, "store.json");
  const store = new DonateStore(storePath);
  const keyPepper = "test-pepper-secret";
  const service = new DonateService(store, {
    signingPrivateKey: privateKey,
    keyPepper,
    publicBaseUrl: "http://127.0.0.1:8787",
    adminToken: "secret-admin",
    allowDemoCheckout: overrides.allowDemoCheckout ?? true,
    maxDevicesPerKey: overrides.maxDevicesPerKey ?? 2,
    challengeTtlSeconds: overrides.challengeTtlSeconds ?? 120,
    stripeWebhookSecret: overrides.stripeWebhookSecret,
  });
  return { pinnedPubKey, privateKey, service, store, storePath, keyPepper };
}

function clientSessionKey(
  clientEcdh: crypto.ECDH,
  serverPubB64u: string,
  clientNonce: string,
  serverNonce: string
): Buffer {
  const shared = clientEcdh.computeSecret(fromBase64Url(serverPubB64u));
  const salt = Buffer.concat([fromBase64Url(clientNonce), fromBase64Url(serverNonce)]);
  return Buffer.from(crypto.hkdfSync("sha256", shared, salt, Buffer.from("file-explorer-donate-v1", "utf8"), 32));
}

function performHandshake(service: DonateService, pinnedPubKey: crypto.KeyObject, deviceId: string) {
  const clientEcdh = crypto.createECDH("prime256v1");
  clientEcdh.generateKeys();
  const clientPub = toBase64Url(clientEcdh.getPublicKey(undefined, "uncompressed"));
  const clientNonce = toBase64Url(crypto.randomBytes(16));

  const initResp = service.initKeyExchange({
    clientEphemeralPubKey: clientPub,
    deviceId,
    clientNonce,
  });

  const okSig = verifyP256Raw(
    pinnedPubKey,
    handshakeTranscript({
      challengeId: initResp.challengeId,
      clientEphemeralPubKey: clientPub,
      serverEphemeralPubKey: initResp.serverEphemeralPubKey,
      clientNonce,
      serverNonce: initResp.serverNonce,
      expiresAt: initResp.expiresAt,
    }),
    initResp.handshakeSignature
  );
  expect(okSig).toBe(true);

  const sessionKey = clientSessionKey(clientEcdh, initResp.serverEphemeralPubKey, clientNonce, initResp.serverNonce);
  return { challengeId: initResp.challengeId, sessionKey };
}

describe("File Explorer Donate Backend (Bun)", () => {
  test("donation checkout validates amount/currency and issues one-time claimable keys", async () => {
    const { service } = setup();

    await expect(service.createCheckoutSession({ amountCents: 50, currency: "usd" })).rejects.toThrow(DonateHttpError);
    await expect(service.createCheckoutSession({ amountCents: 500, currency: "us" })).rejects.toThrow(DonateHttpError);

    const coffee = await service.createCheckoutSession({ amountCents: 300, currency: "usd" });
    expect(coffee.mode).toBe("demo");
    const completed = service.completeDemoCheckout({ sessionId: coffee.sessionId });
    expect(completed.tier).toBe("coffee");
    expect(completed.key).toMatch(/^FE-DONATE-[A-Z2-9]{4}-[A-Z2-9]{4}-[A-Z2-9]{4}-[A-Z2-9]{4}$/);

    // Stripe webhook stores key until claimed once, then clears raw key storage from the session
    const wh = setup({ stripeWebhookSecret: "whsec_claim_test" });
    const whPayload = JSON.stringify({
      type: "checkout.session.completed",
      data: { object: { id: "cs_claim_once", amount_total: 500, currency: "usd" } },
    });
    const ts = Math.floor(Date.now() / 1000);
    const sig = crypto.createHmac("sha256", "whsec_claim_test").update(`${ts}.${whPayload}`).digest("hex");
    expect(wh.service.handleStripeWebhook(whPayload, `t=${ts},v1=${sig}`).minted).toBe(true);

    const firstClaim = wh.service.claimDonationKey({ sessionId: "cs_claim_once" });
    expect(firstClaim.status).toBe("completed");
    expect(firstClaim.key).toMatch(/^FE-DONATE-/);

    const secondClaim = wh.service.claimDonationKey({ sessionId: "cs_claim_once" });
    expect(secondClaim.status).toBe("completed");
    expect(secondClaim.key).toBeUndefined();
  });

  test("full ECDH + HKDF + AES-GCM + ECDSA activation, persistence, replay rejection, device limits, and deactivation", async () => {
    const { pinnedPubKey, service, storePath, keyPepper } = setup({ maxDevicesPerKey: 2 });

    const checkout = await service.createCheckoutSession({ amountCents: 500, currency: "usd" });
    const completed = service.completeDemoCheckout({ sessionId: checkout.sessionId });

    // Activate on Mac #1
    const hs1 = performHandshake(service, pinnedPubKey, "device-mac-1-aaaaaaaaaaaaaaaa");
    const encReq = encryptAesGcm(hs1.sessionKey, hs1.challengeId, {
      challengeId: hs1.challengeId,
      key: completed.key,
      deviceId: "device-mac-1-aaaaaaaaaaaaaaaa",
      appVersion: "1.2.0",
    });
    const encResp = service.activateLicense({ challengeId: hs1.challengeId, ...encReq });
    const resp = decryptAesGcm<{
      valid: boolean;
      entitlement: EntitlementPayload;
      entitlementSignature: string;
    }>(hs1.sessionKey, `${hs1.challengeId}:resp`, encResp);

    expect(resp.valid).toBe(true);
    expect(resp.entitlement.tier).toBe("supporter");
    expect(resp.entitlement.deviceId).toBe("device-mac-1-aaaaaaaaaaaaaaaa");
    expect(verifyP256Raw(pinnedPubKey, entitlementTranscript(resp.entitlement), resp.entitlementSignature)).toBe(true);

    // Replaying the same challengeId is rejected
    expect(() => service.activateLicense({ challengeId: hs1.challengeId, ...encReq })).toThrow(/expired or already used/i);

    // Idempotent re-validation on same Mac #1 succeeds without consuming a second slot
    const hs1Again = performHandshake(service, pinnedPubKey, "device-mac-1-aaaaaaaaaaaaaaaa");
    const encReqAgain = encryptAesGcm(hs1Again.sessionKey, hs1Again.challengeId, {
      challengeId: hs1Again.challengeId,
      key: completed.key.toLowerCase(),
      deviceId: "device-mac-1-aaaaaaaaaaaaaaaa",
    });
    const respAgain = decryptAesGcm<{ valid: boolean }>(
      hs1Again.sessionKey,
      `${hs1Again.challengeId}:resp`,
      service.activateLicense({ challengeId: hs1Again.challengeId, ...encReqAgain })
    );
    expect(respAgain.valid).toBe(true);

    // Activate Mac #2 succeeds, Mac #3 hits maxDevicesPerKey = 2
    const hs2 = performHandshake(service, pinnedPubKey, "device-mac-2-bbbbbbbbbbbbbbbb");
    const resp2 = decryptAesGcm<{ valid: boolean }>(
      hs2.sessionKey,
      `${hs2.challengeId}:resp`,
      service.activateLicense({
        challengeId: hs2.challengeId,
        ...encryptAesGcm(hs2.sessionKey, hs2.challengeId, {
          challengeId: hs2.challengeId,
          key: completed.key,
          deviceId: "device-mac-2-bbbbbbbbbbbbbbbb",
        }),
      })
    );
    expect(resp2.valid).toBe(true);

    const hs3 = performHandshake(service, pinnedPubKey, "device-mac-3-cccccccccccccccc");
    const resp3 = decryptAesGcm<{ valid: boolean; message: string }>(
      hs3.sessionKey,
      `${hs3.challengeId}:resp`,
      service.activateLicense({
        challengeId: hs3.challengeId,
        ...encryptAesGcm(hs3.sessionKey, hs3.challengeId, {
          challengeId: hs3.challengeId,
          key: completed.key,
          deviceId: "device-mac-3-cccccccccccccccc",
        }),
      })
    );
    expect(resp3.valid).toBe(false);
    expect(resp3.message).toMatch(/already active on 2 Macs/i);

    // Verify store persisted activations cleanly to disk (raw key is never stored on key record)
    const persistedRaw = fs.readFileSync(storePath, "utf8");
    expect(persistedRaw).not.toContain(completed.key);
    const reloadedStore = new DonateStore(storePath);
    const record = reloadedStore.getKeyByHash(hashDonationKey(completed.key, keyPepper));
    expect(record?.devices.length).toBe(2);

    // Deactivate Mac #1 -> Mac #3 can now activate
    const hsDeact = performHandshake(service, pinnedPubKey, "device-mac-1-aaaaaaaaaaaaaaaa");
    const deactResp = decryptAesGcm<{ deactivated: boolean; remainingDevices: number }>(
      hsDeact.sessionKey,
      `${hsDeact.challengeId}:resp`,
      service.deactivateLicense({
        challengeId: hsDeact.challengeId,
        ...encryptAesGcm(hsDeact.sessionKey, hsDeact.challengeId, {
          challengeId: hsDeact.challengeId,
          key: completed.key,
          deviceId: "device-mac-1-aaaaaaaaaaaaaaaa",
        }),
      })
    );
    expect(deactResp.deactivated).toBe(true);
    expect(deactResp.remainingDevices).toBe(1);

    const hs3b = performHandshake(service, pinnedPubKey, "device-mac-3-cccccccccccccccc");
    const resp3b = decryptAesGcm<{ valid: boolean }>(
      hs3b.sessionKey,
      `${hs3b.challengeId}:resp`,
      service.activateLicense({
        challengeId: hs3b.challengeId,
        ...encryptAesGcm(hs3b.sessionKey, hs3b.challengeId, {
          challengeId: hs3b.challengeId,
          key: completed.key,
          deviceId: "device-mac-3-cccccccccccccccc",
        }),
      })
    );
    expect(resp3b.valid).toBe(true);
  });

  test("rejects invalid, revoked, tampered, and expired key exchange requests", async () => {
    const { pinnedPubKey, service, store, keyPepper } = setup({ challengeTtlSeconds: -1 });

    // Expired challenge is rejected immediately
    const expiredHs = performHandshake(service, pinnedPubKey, "device-expired-check-123456");
    expect(() =>
      service.activateLicense({
        challengeId: expiredHs.challengeId,
        ...encryptAesGcm(expiredHs.sessionKey, expiredHs.challengeId, {
          challengeId: expiredHs.challengeId,
          key: "FE-DONATE-FAKE-FAKE-FAKE-FAKE",
          deviceId: "device-expired-check-123456",
        }),
      })
    ).toThrow(/expired or already used/i);

    // Fresh service for invalid/revoked key checks
    const fresh = setup();
    const checkout = await fresh.service.createCheckoutSession({ amountCents: 1500, currency: "usd" });
    const completed = fresh.service.completeDemoCheckout({ sessionId: checkout.sessionId });
    expect(completed.tier).toBe("patron");

    // Revoke the key
    const rec = fresh.store.getKeyByHash(hashDonationKey(completed.key, fresh.keyPepper))!;
    rec.status = "revoked";
    fresh.store.saveKey(rec);

    const hsRevoked = performHandshake(fresh.service, fresh.pinnedPubKey, "device-revoked-check-12345");
    const revokedResp = decryptAesGcm<{ valid: boolean; message: string; entitlementSignature?: string }>(
      hsRevoked.sessionKey,
      `${hsRevoked.challengeId}:resp`,
      fresh.service.activateLicense({
        challengeId: hsRevoked.challengeId,
        ...encryptAesGcm(hsRevoked.sessionKey, hsRevoked.challengeId, {
          challengeId: hsRevoked.challengeId,
          key: completed.key,
          deviceId: "device-revoked-check-12345",
        }),
      })
    );
    expect(revokedResp.valid).toBe(false);
    expect(revokedResp.message).toMatch(/revoked/i);
    expect(revokedResp.entitlementSignature).toBeUndefined();

    // Invalid key fails
    const hsFake = performHandshake(fresh.service, fresh.pinnedPubKey, "device-fake-check-1234567");
    const fakeResp = decryptAesGcm<{ valid: boolean; entitlementSignature?: string }>(
      hsFake.sessionKey,
      `${hsFake.challengeId}:resp`,
      fresh.service.activateLicense({
        challengeId: hsFake.challengeId,
        ...encryptAesGcm(hsFake.sessionKey, hsFake.challengeId, {
          challengeId: hsFake.challengeId,
          key: "FE-DONATE-FAKE-FAKE-FAKE-FAKE",
          deviceId: "device-fake-check-1234567",
        }),
      })
    );
    expect(fakeResp.valid).toBe(false);
    expect(fakeResp.entitlementSignature).toBeUndefined();

    // Tampered client ephemeral public key fails
    expect(() =>
      fresh.service.initKeyExchange({
        clientEphemeralPubKey: "not-a-valid-key",
        deviceId: "device-bad-kex-1234567890",
        clientNonce: toBase64Url(crypto.randomBytes(16)),
      })
    ).toThrow(DonateHttpError);
  });

  test("Bun HTTP server handles /health, /donate, checkout-to-activation HTTP flow, Stripe webhooks, and admin stats", async () => {
    const webhookSecret = "whsec_bun_test_12345";
    const { pinnedPubKey, service } = setup({ stripeWebhookSecret: webhookSecret });
    const server = startDonateServer(service, { port: 0, hostname: "127.0.0.1", allowDemoCheckout: true });

    try {
      const base = server.url.toString().replace(/\/$/, "");

      const health = await fetch(`${base}/health`);
      expect(health.status).toBe(200);
      expect(await health.json()).toEqual({ ok: true, service: "file-explorer-donate", runtime: "bun" });

      const donateHtml = await fetch(`${base}/donate`);
      expect(donateHtml.status).toBe(200);
      expect(await donateHtml.text()).toContain("Support File Explorer");

      // HTTP checkout + demo-complete + encrypted activation
      const checkoutRes = await fetch(`${base}/api/v1/donations/checkout`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ amountCents: 500, currency: "usd" }),
      });
      expect(checkoutRes.status).toBe(200);
      const { sessionId } = (await checkoutRes.json()) as { sessionId: string };

      const completeRes = await fetch(`${base}/api/v1/donations/demo-complete`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ sessionId }),
      });
      expect(completeRes.status).toBe(200);
      const { key } = (await completeRes.json()) as { key: string };

      // Encrypted exchange over real HTTP
      const deviceId = "device-http-bun-e2e-1234567890";
      const clientEcdh = crypto.createECDH("prime256v1");
      clientEcdh.generateKeys();
      const clientPub = toBase64Url(clientEcdh.getPublicKey(undefined, "uncompressed"));
      const clientNonce = toBase64Url(crypto.randomBytes(16));

      const initHttp = await fetch(`${base}/api/v1/exchange/init`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ clientEphemeralPubKey: clientPub, deviceId, clientNonce }),
      });
      expect(initHttp.status).toBe(200);
      const initJson = (await initHttp.json()) as {
        challengeId: string;
        serverEphemeralPubKey: string;
        serverNonce: string;
        expiresAt: number;
        handshakeSignature: string;
      };
      expect(
        verifyP256Raw(
          pinnedPubKey,
          handshakeTranscript({
            challengeId: initJson.challengeId,
            clientEphemeralPubKey: clientPub,
            serverEphemeralPubKey: initJson.serverEphemeralPubKey,
            clientNonce,
            serverNonce: initJson.serverNonce,
            expiresAt: initJson.expiresAt,
          }),
          initJson.handshakeSignature
        )
      ).toBe(true);

      const sessionKey = clientSessionKey(clientEcdh, initJson.serverEphemeralPubKey, clientNonce, initJson.serverNonce);
      const encReq = encryptAesGcm(sessionKey, initJson.challengeId, {
        challengeId: initJson.challengeId,
        key,
        deviceId,
        appVersion: "1.2.0",
      });
      const actHttp = await fetch(`${base}/api/v1/license/activate`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ challengeId: initJson.challengeId, ...encReq }),
      });
      expect(actHttp.status).toBe(200);
      const actDecrypted = decryptAesGcm<{ valid: boolean; entitlement: EntitlementPayload; entitlementSignature: string }>(
        sessionKey,
        `${initJson.challengeId}:resp`,
        (await actHttp.json()) as { iv: string; ciphertext: string; tag: string }
      );
      expect(actDecrypted.valid).toBe(true);
      expect(verifyP256Raw(pinnedPubKey, entitlementTranscript(actDecrypted.entitlement), actDecrypted.entitlementSignature)).toBe(true);

      // Stripe webhook with invalid signature -> 400, valid signature -> 200
      const whPayload = JSON.stringify({
        type: "checkout.session.completed",
        data: { object: { id: "cs_bun_999", amount_total: 1000, currency: "usd" } },
      });
      const badWh = await fetch(`${base}/api/v1/donations/webhook`, {
        method: "POST",
        headers: { "Stripe-Signature": "t=123,v1=deadbeef" },
        body: whPayload,
      });
      expect(badWh.status).toBe(400);

      const ts = Math.floor(Date.now() / 1000);
      const sig = crypto.createHmac("sha256", webhookSecret).update(`${ts}.${whPayload}`).digest("hex");
      const okWh = await fetch(`${base}/api/v1/donations/webhook`, {
        method: "POST",
        headers: { "Stripe-Signature": `t=${ts},v1=${sig}` },
        body: whPayload,
      });
      expect(okWh.status).toBe(200);
      expect(await okWh.json()).toEqual({ received: true, minted: true });

      const claimRes = await fetch(`${base}/api/v1/donations/claim`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ sessionId: "cs_bun_999" }),
      });
      const claimed = (await claimRes.json()) as { status: string; key: string };
      expect(claimed.status).toBe("completed");
      expect(claimed.key).toMatch(/^FE-DONATE-/);

      // Admin stats guard
      const unauth = await fetch(`${base}/api/v1/admin/stats`);
      expect(unauth.status).toBe(401);
      const statsRes = await fetch(`${base}/api/v1/admin/stats`, {
        headers: { Authorization: "Bearer secret-admin" },
      });
      expect(statsRes.status).toBe(200);
      const statsJson = (await statsRes.json()) as { totalKeys: number; totalAmountCents: number; totalActivations: number };
      expect(statsJson.totalKeys).toBe(2);
      expect(statsJson.totalAmountCents).toBe(1500);
      expect(statsJson.totalActivations).toBe(1);
    } finally {
      server.stop(true);
    }
  });
});
