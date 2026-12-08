import fs from "node:fs";
import path from "node:path";

export type DeviceActivation = {
  deviceId: string;
  activatedAt: number;
  lastSeenAt: number;
  appVersion?: string;
};

export type DonationKeyRecord = {
  keyHash: string;
  keyPreview: string;
  amountCents: number;
  currency: string;
  tier: string;
  status: "active" | "revoked";
  maxDevices: number;
  devices: DeviceActivation[];
  createdAt: number;
  sessionId: string;
};

export type CheckoutSessionRecord = {
  sessionId: string;
  amountCents: number;
  currency: string;
  status: "pending" | "completed";
  email?: string;
  keyClaimed: boolean;
  issuedKey?: string;
  createdAt: number;
  completedAt?: number;
};

export type KeyExchangeChallenge = {
  challengeId: string;
  clientEphemeralPubKey: string;
  serverEphemeralPubKey: string;
  sessionKey: Buffer;
  deviceId: string;
  clientNonce: string;
  serverNonce: string;
  expiresAt: number;
  consumed: boolean;
};

type PersistedSnapshot = {
  keys: Record<string, DonationKeyRecord>;
  sessions: Record<string, CheckoutSessionRecord>;
};

export class DonateStore {
  private readonly filePath: string | null;
  private keys: Map<string, DonationKeyRecord> = new Map();
  private sessions: Map<string, CheckoutSessionRecord> = new Map();
  private challenges: Map<string, KeyExchangeChallenge> = new Map();

  constructor(filePath: string | null) {
    this.filePath = filePath;
    if (filePath) {
      this.load();
    }
  }

  private load(): void {
    if (!this.filePath || !fs.existsSync(this.filePath)) return;
    const raw = fs.readFileSync(this.filePath, "utf8");
    if (!raw.trim()) return;
    const parsed = JSON.parse(raw) as PersistedSnapshot;
    for (const [k, v] of Object.entries(parsed.keys ?? {})) {
      this.keys.set(k, v);
    }
    for (const [k, v] of Object.entries(parsed.sessions ?? {})) {
      this.sessions.set(k, v);
    }
  }

  private persist(): void {
    if (!this.filePath) return;
    const dir = path.dirname(this.filePath);
    fs.mkdirSync(dir, { recursive: true });
    const snapshot: PersistedSnapshot = {
      keys: Object.fromEntries(this.keys.entries()),
      sessions: Object.fromEntries(this.sessions.entries()),
    };
    const tmpPath = `${this.filePath}.tmp-${process.pid}`;
    fs.writeFileSync(tmpPath, JSON.stringify(snapshot, null, 2), "utf8");
    fs.renameSync(tmpPath, this.filePath);
  }

  putChallenge(challenge: KeyExchangeChallenge): void {
    this.pruneExpiredChallenges();
    this.challenges.set(challenge.challengeId, challenge);
  }

  consumeChallenge(challengeId: string, nowSec: number): KeyExchangeChallenge | null {
    const ch = this.challenges.get(challengeId);
    if (!ch) return null;
    this.challenges.delete(challengeId);
    if (ch.consumed || nowSec > ch.expiresAt) return null;
    ch.consumed = true;
    return ch;
  }

  private pruneExpiredChallenges(): void {
    const now = Math.floor(Date.now() / 1000);
    for (const [id, ch] of this.challenges.entries()) {
      if (ch.consumed || now > ch.expiresAt) {
        this.challenges.delete(id);
      }
    }
  }

  getKeyByHash(keyHash: string): DonationKeyRecord | undefined {
    return this.keys.get(keyHash);
  }

  saveKey(record: DonationKeyRecord): void {
    this.keys.set(record.keyHash, record);
    this.persist();
  }

  getSession(sessionId: string): CheckoutSessionRecord | undefined {
    return this.sessions.get(sessionId);
  }

  saveSession(session: CheckoutSessionRecord): void {
    this.sessions.set(session.sessionId, session);
    this.persist();
  }

  stats(): {
    totalKeys: number;
    activeKeys: number;
    totalActivations: number;
    totalAmountCents: number;
    completedDonations: number;
  } {
    let activeKeys = 0;
    let totalActivations = 0;
    let totalAmountCents = 0;
    for (const rec of this.keys.values()) {
      if (rec.status === "active") activeKeys += 1;
      totalActivations += rec.devices.length;
      totalAmountCents += rec.amountCents;
    }
    let completedDonations = 0;
    for (const s of this.sessions.values()) {
      if (s.status === "completed") completedDonations += 1;
    }
    return {
      totalKeys: this.keys.size,
      activeKeys,
      totalActivations,
      totalAmountCents,
      completedDonations,
    };
  }
}
