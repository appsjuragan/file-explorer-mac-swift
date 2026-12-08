import crypto from "node:crypto";

export type EncryptedBox = {
  iv: string;
  ciphertext: string;
  tag: string;
};

export type EntitlementPayload = {
  valid: boolean;
  keyId: string;
  tier: string;
  deviceId: string;
  issuedAt: number;
  recheckAt: number;
  nonce: string;
};

const HKDF_INFO = Buffer.from("file-explorer-donate-v1", "utf8");
const KEY_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";

export function toBase64Url(buf: Buffer | Uint8Array): string {
  return Buffer.from(buf).toString("base64url");
}

export function fromBase64Url(str: string): Buffer {
  return Buffer.from(str, "base64url");
}

export function importRootPrivateKey(pkcs8PemBase64: string): crypto.KeyObject {
  const pem = Buffer.from(pkcs8PemBase64.trim(), "base64").toString("utf8");
  return crypto.createPrivateKey({ key: pem, format: "pem", type: "pkcs8" });
}

export function exportPublicKeyX963Base64(publicKey: crypto.KeyObject): string {
  const jwk = publicKey.export({ format: "jwk" });
  if (!jwk.x || !jwk.y) throw new Error("Expected EC P-256 public key");
  const x = Buffer.from(jwk.x, "base64url");
  const y = Buffer.from(jwk.y, "base64url");
  return Buffer.concat([Buffer.from([0x04]), x, y]).toString("base64");
}

export function importX963P256PublicKey(base64urlOrBase64: string): crypto.KeyObject {
  const raw = Buffer.from(base64urlOrBase64, base64urlOrBase64.includes("-") || base64urlOrBase64.includes("_") ? "base64url" : "base64");
  if (raw.length !== 65 || raw[0] !== 0x04) {
    throw new Error("Invalid P-256 uncompressed X9.63 public key");
  }
  const x = raw.subarray(1, 33).toString("base64url");
  const y = raw.subarray(33, 65).toString("base64url");
  return crypto.createPublicKey({
    key: { kty: "EC", crv: "P-256", x, y },
    format: "jwk",
  });
}

export function generateEphemeralP256(): {
  ecdh: crypto.ECDH;
  publicKeyX963B64u: string;
} {
  const ecdh = crypto.createECDH("prime256v1");
  ecdh.generateKeys();
  const rawPub = ecdh.getPublicKey(undefined, "uncompressed");
  return {
    ecdh,
    publicKeyX963B64u: toBase64Url(rawPub),
  };
}

export function deriveSessionKey(
  serverEcdh: crypto.ECDH,
  clientPublicKeyB64u: string,
  clientNonceB64u: string,
  serverNonceB64u: string
): Buffer {
  const clientPubRaw = fromBase64Url(clientPublicKeyB64u);
  if (clientPubRaw.length !== 65 || clientPubRaw[0] !== 0x04) {
    throw new Error("Invalid client ephemeral public key");
  }
  // Validate the point by importing as JWK first
  importX963P256PublicKey(clientPublicKeyB64u);

  const sharedSecret = serverEcdh.computeSecret(clientPubRaw);
  const salt = Buffer.concat([fromBase64Url(clientNonceB64u), fromBase64Url(serverNonceB64u)]);
  const derived = crypto.hkdfSync("sha256", sharedSecret, salt, HKDF_INFO, 32);
  return Buffer.from(derived);
}

export function signP256Raw(privateKey: crypto.KeyObject, message: string | Buffer): string {
  const data = typeof message === "string" ? Buffer.from(message, "utf8") : message;
  const sig = crypto.sign("sha256", data, { key: privateKey, dsaEncoding: "ieee-p1363" });
  return toBase64Url(sig);
}

export function verifyP256Raw(publicKey: crypto.KeyObject, message: string | Buffer, signatureB64u: string): boolean {
  const data = typeof message === "string" ? Buffer.from(message, "utf8") : message;
  const sig = fromBase64Url(signatureB64u);
  if (sig.length !== 64) return false;
  return crypto.verify("sha256", data, { key: publicKey, dsaEncoding: "ieee-p1363" }, sig);
}

export function encryptAesGcm(sessionKey: Buffer, aad: string, payload: unknown): EncryptedBox {
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv("aes-256-gcm", sessionKey, iv);
  cipher.setAAD(Buffer.from(aad, "utf8"));
  const plaintext = Buffer.from(JSON.stringify(payload), "utf8");
  const ciphertext = Buffer.concat([cipher.update(plaintext), cipher.final()]);
  const tag = cipher.getAuthTag();
  return {
    iv: toBase64Url(iv),
    ciphertext: toBase64Url(ciphertext),
    tag: toBase64Url(tag),
  };
}

export function decryptAesGcm<T>(sessionKey: Buffer, aad: string, box: EncryptedBox): T {
  const iv = fromBase64Url(box.iv);
  const ciphertext = fromBase64Url(box.ciphertext);
  const tag = fromBase64Url(box.tag);
  if (iv.length !== 12 || tag.length !== 16) {
    throw new Error("Malformed encrypted payload");
  }
  const decipher = crypto.createDecipheriv("aes-256-gcm", sessionKey, iv);
  decipher.setAAD(Buffer.from(aad, "utf8"));
  decipher.setAuthTag(tag);
  const plain = Buffer.concat([decipher.update(ciphertext), decipher.final()]);
  return JSON.parse(plain.toString("utf8")) as T;
}

export function handshakeTranscript(params: {
  challengeId: string;
  clientEphemeralPubKey: string;
  serverEphemeralPubKey: string;
  clientNonce: string;
  serverNonce: string;
  expiresAt: number;
}): string {
  return [
    "fe-donate-kex-v1",
    params.challengeId,
    params.clientEphemeralPubKey,
    params.serverEphemeralPubKey,
    params.clientNonce,
    params.serverNonce,
    String(params.expiresAt),
  ].join("|");
}

export function entitlementTranscript(e: EntitlementPayload): string {
  return [
    "fe-donate-entitlement-v1",
    e.valid ? "1" : "0",
    e.keyId,
    e.tier,
    e.deviceId,
    String(e.issuedAt),
    String(e.recheckAt),
    e.nonce,
  ].join("|");
}

export function generateDonationKey(): string {
  const groups: string[] = [];
  for (let g = 0; g < 4; g++) {
    let part = "";
    for (let i = 0; i < 4; i++) {
      part += KEY_ALPHABET[crypto.randomInt(0, KEY_ALPHABET.length)];
    }
    groups.push(part);
  }
  return `FE-DONATE-${groups.join("-")}`;
}

export function normalizeDonationKey(raw: string): string {
  return raw.trim().toUpperCase().replace(/\s+/g, "");
}

export function maskDonationKey(normalizedKey: string): string {
  const parts = normalizedKey.split("-");
  const tail = parts[parts.length - 1] || "****";
  return `FE-DONATE-••••-••••-••••-${tail}`;
}

export function hashDonationKey(normalizedKey: string, pepper: string): string {
  return crypto.createHmac("sha256", pepper).update(normalizedKey).digest("hex");
}

export function safeEqualStrings(a: string, b: string): boolean {
  const ba = Buffer.from(a, "utf8");
  const bb = Buffer.from(b, "utf8");
  if (ba.length !== bb.length) return false;
  return crypto.timingSafeEqual(ba, bb);
}

export function verifyStripeWebhookSignature(
  rawBody: string,
  sigHeader: string | undefined,
  webhookSecret: string,
  toleranceSeconds = 300
): boolean {
  if (!sigHeader || !webhookSecret) return false;
  const parts = sigHeader.split(",").map((p) => p.trim());
  let timestamp = 0;
  const signatures: string[] = [];
  for (const part of parts) {
    const [k, v] = part.split("=", 2);
    if (k === "t") timestamp = Number(v);
    if (k === "v1" && v) signatures.push(v);
  }
  if (!Number.isFinite(timestamp) || timestamp <= 0 || signatures.length === 0) return false;
  const now = Math.floor(Date.now() / 1000);
  if (Math.abs(now - timestamp) > toleranceSeconds) return false;
  const expected = crypto
    .createHmac("sha256", webhookSecret)
    .update(`${timestamp}.${rawBody}`)
    .digest("hex");
  return signatures.some((sig) => safeEqualStrings(sig, expected));
}
