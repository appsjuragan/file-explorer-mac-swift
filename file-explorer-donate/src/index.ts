import type crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { importRootPrivateKey } from "./crypto.ts";
import { startDonateServer } from "./server.ts";
import { DonateService } from "./service.ts";
import { DonateStore } from "./storage.ts";

const rootDir = path.resolve(import.meta.dir, "..");

function loadSigningKey(): { privateKey: crypto.KeyObject; usingDevKey: boolean } {
  const envKey = process.env.DONATE_SIGNING_PRIVATE_KEY;
  if (envKey && envKey.trim()) {
    return { privateKey: importRootPrivateKey(envKey), usingDevKey: false };
  }
  const devPath = path.join(rootDir, "dev-keys.json");
  if (!fs.existsSync(devPath)) {
    throw new Error("DONATE_SIGNING_PRIVATE_KEY is not set and dev-keys.json is missing. Run `bun run keygen`.");
  }
  const dev = JSON.parse(fs.readFileSync(devPath, "utf8")) as { privateKeyPkcs8PemBase64: string };
  return { privateKey: importRootPrivateKey(dev.privateKeyPkcs8PemBase64), usingDevKey: true };
}

const port = Number(process.env.PORT ?? "8787");
const host = process.env.HOST ?? "127.0.0.1";
const publicBaseUrl = (process.env.PUBLIC_BASE_URL ?? `http://${host === "0.0.0.0" ? "127.0.0.1" : host}:${port}`).replace(/\/$/, "");
const dataFile = path.resolve(rootDir, process.env.DATA_FILE ?? "./data/donate-store.json");
const allowDemoCheckout = (process.env.ALLOW_DEMO_CHECKOUT ?? "1") !== "0";
const keyPepper = process.env.DONATE_KEY_PEPPER ?? "dev-only-change-in-production";

const { privateKey, usingDevKey } = loadSigningKey();
if (usingDevKey) {
  console.warn("[file-explorer-donate] Using dev-keys.json signing key. Set DONATE_SIGNING_PRIVATE_KEY in production.");
}

const store = new DonateStore(dataFile);
const service = new DonateService(store, {
  signingPrivateKey: privateKey,
  keyPepper,
  publicBaseUrl,
  adminToken: process.env.ADMIN_TOKEN,
  stripeSecretKey: process.env.STRIPE_SECRET_KEY,
  stripeWebhookSecret: process.env.STRIPE_WEBHOOK_SECRET,
  allowDemoCheckout,
});

const server = startDonateServer(service, {
  port,
  hostname: host,
  allowDemoCheckout,
});

console.log(`[file-explorer-donate] Bun server listening on ${server.url}`);
