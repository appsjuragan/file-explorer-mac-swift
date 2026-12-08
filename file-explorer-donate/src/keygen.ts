import crypto from "node:crypto";
import { exportPublicKeyX963Base64 } from "./crypto.ts";

const { publicKey, privateKey } = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
const x963Base64 = exportPublicKeyX963Base64(publicKey);
const privPem = privateKey.export({ type: "pkcs8", format: "pem" });
const privBase64 = Buffer.from(privPem, "utf8").toString("base64");

console.log("Generated P-256 ECDSA root keypair:\n");
console.log("1) Set server env secret:");
console.log(`DONATE_SIGNING_PRIVATE_KEY=${privBase64}\n`);
console.log("2) Pin this uncompressed X9.63 public key in DonationService.swift:");
console.log(x963Base64);
