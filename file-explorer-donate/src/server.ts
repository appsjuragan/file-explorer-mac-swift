import { renderDonatePage } from "./donatePage.ts";
import { DonateHttpError, type DonateService } from "./service.ts";

const MAX_BODY_BYTES = 32 * 1024;

class RateLimiter {
  private readonly hits: Map<string, number[]> = new Map();
  private readonly maxRequests: number;
  private readonly windowMs: number;

  constructor(maxRequests = 80, windowMs = 60_000) {
    this.maxRequests = maxRequests;
    this.windowMs = windowMs;
  }

  allow(ip: string): boolean {
    const now = Date.now();
    const cutoff = now - this.windowMs;
    const recent = (this.hits.get(ip) ?? []).filter((t) => t > cutoff);
    if (recent.length >= this.maxRequests) {
      this.hits.set(ip, recent);
      return false;
    }
    recent.push(now);
    this.hits.set(ip, recent);
    return true;
  }
}

export type DonateServerOptions = {
  port?: number;
  hostname?: string;
  allowDemoCheckout: boolean;
};

export function startDonateServer(service: DonateService, options: DonateServerOptions) {
  const limiter = new RateLimiter(80, 60_000);

  return Bun.serve({
    port: options.port ?? 8787,
    hostname: options.hostname ?? "0.0.0.0",
    maxRequestBodySize: MAX_BODY_BYTES,
    async fetch(req, server) {
      try {
        const url = new URL(req.url);
        const method = req.method.toUpperCase();
        const ip = server.requestIP(req)?.address ?? "unknown";

        if (url.pathname.startsWith("/api/") && !limiter.allow(ip)) {
          return jsonResponse(429, { error: "Too many requests. Try again shortly." });
        }

        if (method === "GET" && (url.pathname === "/" || url.pathname === "/health")) {
          return jsonResponse(200, { ok: true, service: "file-explorer-donate", runtime: "bun" });
        }

        if (method === "GET" && url.pathname === "/donate") {
          return new Response(renderDonatePage(options.allowDemoCheckout), {
            status: 200,
            headers: {
              "Content-Type": "text/html; charset=utf-8",
              "Cache-Control": "no-store",
            },
          });
        }

        if (method === "POST" && url.pathname === "/api/v1/exchange/init") {
          return jsonResponse(200, service.initKeyExchange(await readJson(req)));
        }

        if (method === "POST" && (url.pathname === "/api/v1/license/activate" || url.pathname === "/api/v1/license/validate")) {
          return jsonResponse(200, service.activateLicense(await readJson(req)));
        }

        if (method === "POST" && url.pathname === "/api/v1/license/deactivate") {
          return jsonResponse(200, service.deactivateLicense(await readJson(req)));
        }

        if (method === "POST" && url.pathname === "/api/v1/donations/checkout") {
          return jsonResponse(200, await service.createCheckoutSession(await readJson(req)));
        }

        if (method === "POST" && url.pathname === "/api/v1/donations/demo-complete") {
          return jsonResponse(200, service.completeDemoCheckout(await readJson(req)));
        }

        if (method === "POST" && url.pathname === "/api/v1/donations/claim") {
          return jsonResponse(200, service.claimDonationKey(await readJson(req)));
        }

        if (method === "POST" && url.pathname === "/api/v1/donations/webhook") {
          const raw = await readLimitedText(req);
          const sig = req.headers.get("stripe-signature") ?? undefined;
          return jsonResponse(200, service.handleStripeWebhook(raw, sig));
        }

        if (method === "GET" && url.pathname === "/api/v1/admin/stats") {
          const auth = req.headers.get("authorization") ?? undefined;
          return jsonResponse(200, service.getAdminStats(auth));
        }

        return jsonResponse(404, { error: "Not found" });
      } catch (err) {
        if (err instanceof DonateHttpError) {
          return jsonResponse(err.status, { error: err.message });
        }
        const message = err instanceof Error ? err.message : "Internal server error";
        return jsonResponse(500, { error: message });
      }
    },
  });
}

async function readLimitedText(req: Request): Promise<string> {
  const buf = await req.arrayBuffer();
  if (buf.byteLength > MAX_BODY_BYTES) {
    throw new DonateHttpError(413, "Request body too large.");
  }
  return new TextDecoder().decode(buf);
}

async function readJson(req: Request): Promise<unknown> {
  const raw = await readLimitedText(req);
  if (!raw.trim()) return {};
  try {
    return JSON.parse(raw);
  } catch {
    throw new DonateHttpError(400, "Invalid JSON body.");
  }
}

function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
    },
  });
}
