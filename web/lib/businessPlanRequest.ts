/**
 * JChat 3.0 — the logic of POST /api/business-plan-request (Custom-plan request form of /pricing/business), kept apart from the route file
 * so it can be unit-tested with fake dependencies (no real hCaptcha, no Supabase). app/api/business-plan-request/route.ts only wires the real ones.
 *
 * Closed by default in production (WEB-3, P04-04): if HCAPTCHA_SECRET or IP_HASH_SECRET is missing the endpoint answers 500 and logs the NAME of the
 * missing variable (never a value), instead of silently skipping the captcha or hashing IPs with a public salt. Outside production (local dev, tests)
 * the old behaviour stays: no secret → captcha off, default salt.
 *
 * Besides: only `Content-Type: application/json`, and a browser request must come from one of our own origins (Origin header, or Sec-Fetch-Site when
 * there is no Origin). A request with neither header (curl, server-to-server) is not a browser CSRF vector and is left to the captcha + rate limits.
 *
 * Responses:  200 {ok:true}  ·  422 {ok:false, code:'INVALID'}  ·  429 {ok:false, code:'RATE_LIMIT'}  ·  400 {ok:false, code:'CAPTCHA'}
 *             ·  403 / 415 {ok:false, code:'INVALID'}  ·  500 {ok:false, code:'ERROR'}.
 */

import { createHmac } from "node:crypto";
import { isAllowedParentOrigin } from "@/lib/embedOrigins";
import { clientIp } from "@/lib/clientIp";

const DEV_IP_HASH_SALT = "jchat-business-plan-requests";

export interface PlanRequestEnv {
  NODE_ENV?: string;
  HCAPTCHA_SECRET?: string;
  IP_HASH_SECRET?: string;
}

export interface PlanRequestRpcArgs {
  p_business_name: string;
  p_locations_count: number;
  p_phone: string;
  p_email: string;
  p_message: string;
  p_locale: string;
  p_ip_hash?: string;
  p_user_id?: string;
}

export interface PlanRequestDeps {
  env: PlanRequestEnv;
  fetchImpl: typeof fetch;
  adminConfigured: boolean;
  /** Calls the RPC `submit_business_plan_request_server` with the server key. */
  submit: (args: PlanRequestRpcArgs) => Promise<{ data: unknown; error: { message: string } | null }>;
  /** The visitor's own session id (null for a guest). */
  getUserId: () => Promise<string | null>;
  logError: (message: string) => void;
}

const json = (body: Record<string, unknown>, status: number) => Response.json(body, { status });
const invalid = (status: number) => json({ ok: false, code: "INVALID" }, status);
const text = (value: unknown): string | null => (typeof value === "string" ? value : null);

export const isJsonContentType = (value: string | null): boolean => /^\s*application\/json\s*(;|$)/i.test(value ?? "");

/**
 * Is this request from one of our own pages? Origin wins when present: our allow-list (jchat.cloud, *.jchat.cloud, localhost outside
 * production; lib/embedOrigins.ts) or the host the request was addressed to (Vercel preview deployments, local ports). Without Origin,
 * Sec-Fetch-Site decides when the browser sends it; with neither header the request is not from a browser page and passes.
 */
export function isOwnRequest(headers: { get(name: string): string | null }, isProduction: boolean): boolean {
  const origin = headers.get("origin");
  if (origin) {
    if (isAllowedParentOrigin(origin, isProduction)) return true;
    let url: URL;
    try {
      url = new URL(origin);
    } catch {
      return false;
    }
    // Same host as the request was addressed to (Vercel previews, a local `next start`); https only, except localhost.
    const local = url.hostname === "localhost" || url.hostname === "127.0.0.1";
    if (url.protocol !== "https:" && !(local && url.protocol === "http:")) return false;
    const target = (headers.get("x-forwarded-host") ?? headers.get("host") ?? "").split(",")[0].trim().toLowerCase();
    return target !== "" && url.host.toLowerCase() === target;
  }
  const site = headers.get("sec-fetch-site");
  return site === null || site === "same-origin";
}

/** hCaptcha server check. `secret` empty (only reachable outside production) → captcha off: let the request through. */
async function captchaPassed(token: unknown, secret: string, fetchImpl: typeof fetch): Promise<boolean> {
  if (!secret) return true;
  if (typeof token !== "string" || token.length === 0) return false;
  try {
    const res = await fetchImpl("https://api.hcaptcha.com/siteverify", {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({ secret, response: token }),
      signal: AbortSignal.timeout(5000),
    });
    const body = (await res.json()) as { success?: boolean };
    return body.success === true;
  } catch {
    return false;
  }
}

export async function handleBusinessPlanRequest(req: Request, deps: PlanRequestDeps): Promise<Response> {
  const isProduction = deps.env.NODE_ENV === "production";
  const captchaSecret = deps.env.HCAPTCHA_SECRET?.trim() ?? "";
  const ipSecret = deps.env.IP_HASH_SECRET?.trim() ?? "";

  if (isProduction) {
    const missing = [!captchaSecret && "HCAPTCHA_SECRET", !ipSecret && "IP_HASH_SECRET"].filter(Boolean);
    if (missing.length > 0) {
      deps.logError(`[business-plan-request] closed: ${missing.join(", ")} not set in production`);
      return json({ ok: false, code: "ERROR" }, 500);
    }
  }

  if (!isOwnRequest(req.headers, isProduction)) return invalid(403);
  if (!isJsonContentType(req.headers.get("content-type"))) return invalid(415);

  let body: Record<string, unknown>;
  try {
    const parsed: unknown = await req.json();
    if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) return invalid(422);
    body = parsed as Record<string, unknown>;
  } catch {
    return invalid(422);
  }

  const name = text(body.business_name);
  const email = text(body.email);
  const locations = Number(body.locations_count);
  if (name === null || email === null || !Number.isInteger(locations)) return invalid(422);

  if (!(await captchaPassed(body.captcha_token, captchaSecret, deps.fetchImpl))) {
    return json({ ok: false, code: "CAPTCHA" }, 400);
  }

  if (!deps.adminConfigured) {
    deps.logError("[business-plan-request] SB_SECRET_KEY / SUPABASE_URL not configured");
    return json({ ok: false, code: "ERROR" }, 500);
  }

  const userId = await deps.getUserId();
  const ip = clientIp(req.headers);
  const ipHash = ip ? createHmac("sha256", ipSecret || DEV_IP_HASH_SALT).update(ip).digest("hex") : undefined;

  const { data, error } = await deps.submit({
    p_business_name: name,
    p_locations_count: locations,
    p_phone: text(body.phone) ?? "",
    p_email: email,
    p_message: text(body.message) ?? "",
    p_locale: text(body.locale) ?? "",
    p_ip_hash: ipHash,
    p_user_id: userId ?? undefined,
  });
  if (error) {
    deps.logError(`[business-plan-request] rpc failed: ${error.message}`);
    return json({ ok: false, code: "ERROR" }, 500);
  }

  const result = data as { ok?: boolean; code?: string } | null;
  if (result?.ok === true) return json({ ok: true }, 200);
  if (result?.code === "RATE_LIMIT") return json({ ok: false, code: "RATE_LIMIT" }, 429);
  return invalid(422);
}
