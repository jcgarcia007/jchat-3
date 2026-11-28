/**
 * JChat 3.0 — Payments Edge Function (Task 3.6)
 * Runtime: Deno (Supabase Edge Functions)
 *
 * RULE 4: ALL Stripe calls live here. The client never creates a
 * PaymentIntent/SetupIntent — it only receives a client_secret.
 *
 * Actions (POST { action, ...params }):
 *   ensure_customer | quote_order | create_payment_intent | create_setup_intent
 *   (+ waiter/tab actions below)
 *
 * quote_order prices an order exactly like create_payment_intent but creates nothing; the app
 * shows its answer and sends back expected_total_cents, so create_payment_intent answers
 * 409 { code: 'TOTAL_CHANGED' } instead of charging a different amount.
 *
 * Required secrets: STRIPE_SECRET_KEY, SUPABASE_URL, SB_SECRET_KEY,
 *   EXPO_PUBLIC_STRIPE_PK (returned to client). See README.md.
 *
 * Security (P0-2, P0-3 — 2026-06-24; FIX #7 — 2026-07-08):
 *   ALL three actions verify the caller's JWT (verifyCaller) and operate on the
 *   verified authUserId — never body.user_id. create_payment_intent also
 *   recalculates all order amounts from the DB. The client-supplied
 *   total/subtotal/tax/discount are ignored; only tip_cents comes from the client
 *   (validated + capped at 200% of server subtotal). discount_cents is always 0
 *   (the app has no discounts). Tax: effective_tax_rate (business → state table → none).
 *
 * NOTE: user email is read from auth.users via the admin API (public.users has
 * no email column).
 */

import Stripe from "npm:stripe@16.2.0";
import { createClient, type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.44.4";
import { createAdminClient, getPublishableKey } from "../_shared/supabaseAdmin.ts";
import { paymentsGate, type FlagsReader } from "../_shared/paymentsSwitch.ts";
import { businessChargeGate, buildConnectPiParams } from "../_shared/connect.ts";
import { finiteCoord, venueIsClosed, venueOrderCheck, venueOrderGate } from "../_shared/venue.ts";
import {
  priceLinesFromDb,
  computeTaxCents,
  computeQuoteHash,
  getEffectiveTaxRate,
  type PriceableItem,
} from "../_shared/pricing.ts";

/** Supabase client bound to the CALLER's JWT (RLS + auth.uid() apply). */
// deno-lint-ignore no-explicit-any
type UserClient = SupabaseClient<any, "public", any>;

function getAdminClient() {
  return createAdminClient();
}

function getStripe(): Stripe {
  const key = Deno.env.get("STRIPE_SECRET_KEY");
  if (!key) throw new Error("Missing STRIPE_SECRET_KEY");
  return new Stripe(key, { apiVersion: "2024-06-20" });
}

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  // supabase-js always sends apikey + x-client-info; omitting them makes the browser
  // block the request after a successful preflight (only OPTIONS reaches the function).
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json", ...CORS_HEADERS } });
}
function errorResponse(message: string, status = 400): Response {
  return jsonResponse({ error: message }, status);
}

/**
 * Verify the caller's JWT (FIX #7). Returns { authUserId } or a 401/500 Response.
 * Same pattern as subscriptions/index.ts. authUserId is the ONLY trusted user
 * identity — body.user_id must never be used for auth or DB lookups.
 */
// Returns the caller's id AND the JWT-scoped client that proved it. The client is
// what lets an action ask the DB a question *as the caller* (e.g. RLS helpers like
// is_waiter_of_table, which read auth.uid()); the admin client would bypass that
// and answer for the service role, i.e. check nothing. Additive: existing callers
// destructure only authUserId.
async function verifyCaller(
  req: Request,
): Promise<{ authUserId: string; userClient: UserClient } | Response> {
  const authHeader = req.headers.get("Authorization");
  if (!authHeader?.startsWith("Bearer ")) {
    return errorResponse("Missing or invalid Authorization header", 401);
  }
  const anonKey = getPublishableKey();
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  if (!anonKey || !supabaseUrl) {
    console.error("[payments] publishable key or SUPABASE_URL not set");
    return errorResponse("Internal server error", 500);
  }
  const userClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authHeader } },
  });
  const { data: { user }, error: authError } = await userClient.auth.getUser();
  if (authError || !user) return errorResponse("Unauthorized", 401);
  return { authUserId: user.id, userClient };
}

interface CartItem { menu_item_id: string; name: string; qty: number; price_cents: number; options?: Record<string, unknown>; special_instructions?: string | null; }
interface OrderPayload { business_id: string; user_id: string; room_id?: string | null; order_type: "table" | "counter" | "gift"; gift_recipient_id?: string | null; subtotal_cents: number; tax_cents: number; tip_cents: number; discount_cents: number; total_cents: number; promo_code?: string | null; special_instructions?: string | null; table_label?: string | null; table_qr_token?: string | null; lat?: number | null; lng?: number | null; items: CartItem[]; }

/** Email lives in auth.users, not public.users — fetch via the admin API. */
async function userEmail(db: ReturnType<typeof getAdminClient>, userId: string): Promise<string | undefined> {
  const { data } = await db.auth.admin.getUserById(userId);
  return data.user?.email ?? undefined;
}

// FIX #7: operates on the JWT-verified caller (authUserId); body.user_id is ignored.
async function handleEnsureCustomer(authUserId: string): Promise<Response> {
  const db = getAdminClient();
  const stripe = getStripe();
  const { data: user, error: userErr } = await db.from("users").select("id, display_name, stripe_customer_id").eq("id", authUserId).maybeSingle();
  if (userErr) return errorResponse(`DB error: ${userErr.message}`, 500);
  if (!user) return errorResponse("User not found", 404);
  if (user.stripe_customer_id) return jsonResponse({ customer_id: user.stripe_customer_id });
  const customer = await stripe.customers.create({ email: await userEmail(db, authUserId), name: user.display_name ?? undefined, metadata: { supabase_user_id: authUserId } });
  const { error: updateErr } = await db.from("users").update({ stripe_customer_id: customer.id }).eq("id", authUserId);
  if (updateErr) console.error("[payments] failed to save stripe_customer_id:", updateErr);
  return jsonResponse({ customer_id: customer.id });
}


/** Everything an order quote / payment is built from — all of it server-owned. */
interface Quote {
  businessId: string;
  business: { id: string; stripe_account_id: string | null };
  items: CartItem[];
  lineUnitCents: number[];
  resolvedOptions: Record<string, unknown>[];
  names: string[];
  subtotalCents: number;
  taxRate: number;
  taxSource: string;
  taxCents: number;
  tipCents: number;
  discountCents: number;
  totalCents: number;
}

function quoteBreakdown(q: Quote) {
  return {
    subtotalCents: q.subtotalCents,
    taxCents: q.taxCents,
    taxRate: q.taxRate,
    taxSource: q.taxSource,
    tipCents: q.tipCents,
    discountCents: q.discountCents,
    totalCents: q.totalCents,
  };
}

/**
 * Validate the order body and re-price it from the DB: items (exists / same business /
 * available / modifier rules), tax (effective_tax_rate: business → state → none), tip
 * (the only client amount, capped at 200% of the server subtotal) and total. Shared by
 * quote_order and create_payment_intent so both always agree. Returns a Response on failure.
 */
async function buildQuote(
  db: ReturnType<typeof getAdminClient>,
  payload: OrderPayload,
): Promise<Quote | Response> {
  const { business_id, order_type, items } = payload;
  // tip_cents is the only client-supplied amount we accept; all others are recalculated.
  const clientTipCents = typeof payload.tip_cents === "number" ? payload.tip_cents : 0;

  if (!business_id) return errorResponse("order.business_id is required");
  if (!order_type || !["table", "counter", "gift"].includes(order_type)) {
    return errorResponse("order.order_type must be table, counter, or gift");
  }

  // Guard: non-empty cart
  if (!Array.isArray(items) || items.length === 0) return errorResponse("Cart is empty");

  // Validate per-line structure before any DB call
  for (const it of items) {
    if (typeof it.menu_item_id !== "string" || !it.menu_item_id) {
      return errorResponse("Each item must have a menu_item_id");
    }
    if (!Number.isInteger(it.qty) || it.qty < 1) {
      return errorResponse(`Invalid qty for item ${it.menu_item_id}`);
    }
  }

  // ── Business (Stripe Connect account + gating state) ──────────────────────
  const { data: business, error: bizErr } = await db
    .from("businesses")
    .select("id, stripe_account_id, status, stripe_charges_enabled")
    .eq("id", business_id)
    .maybeSingle();
  if (bizErr) return errorResponse(`DB error: ${bizErr.message}`, 500);
  if (!business) return errorResponse("Business not found", 404);

  // Connect preconditions (gates only — amount recalculation is unchanged): the business
  // must be able to LEGITIMATELY receive this money before anything is quoted or charged.
  const gate = businessChargeGate(business as {
    stripe_account_id: string | null;
    status: string | null;
    stripe_charges_enabled: boolean | null;
  });
  if (gate) return jsonResponse({ error: gate.error, ...(gate.code ? { code: gate.code } : {}) }, gate.status);

  // ── Validate items + server-side recalculation (P0-2 + FIX #6 modifiers) ──
  const priced = await priceLinesFromDb(db, business_id, items, { enforceModifierRules: true });
  if ("error" in priced) {
    return jsonResponse({ error: priced.error, ...(priced.code ? { code: priced.code } : {}) }, priced.status ?? 400);
  }

  // ── Tax: ONE rule (business rate → state table → none). Never an invented rate. ──
  const tax = await getEffectiveTaxRate(db, business_id);
  if ("error" in tax) return errorResponse(tax.error, 500);
  const taxCents = computeTaxCents(priced.subtotalCents, tax.rate);

  // Tip: validate non-negative integer, capped at 200% of server subtotal.
  const maxTipCents = priced.subtotalCents * 2;
  if (!Number.isInteger(clientTipCents) || clientTipCents < 0 || clientTipCents > maxTipCents) {
    return errorResponse(`tip_cents out of range (0–${maxTipCents})`);
  }

  // The app has no discounts (MVP): the discount is always 0.
  const discountCents = 0;

  const totalCents = priced.subtotalCents + taxCents + clientTipCents - discountCents;
  if (totalCents < 50) return errorResponse("Total is below Stripe minimum ($0.50)");

  return {
    businessId: business_id,
    business: business as { id: string; stripe_account_id: string | null },
    items,
    lineUnitCents: priced.lineUnitCents,
    resolvedOptions: priced.resolvedOptions,
    names: priced.names,
    subtotalCents: priced.subtotalCents,
    taxRate: tax.rate,
    taxSource: tax.source,
    taxCents,
    tipCents: clientTipCents,
    discountCents,
    totalCents,
  };
}

/**
 * quote_order — same body and validation as create_payment_intent, but creates NOTHING
 * (no PaymentIntent, no pending cart). The app shows exactly what comes back, and uses
 * quote_hash as the payment idempotency key.
 */
async function handleQuoteOrder(body: Record<string, unknown>, userClient: UserClient): Promise<Response> {
  const payload = body.order as OrderPayload | undefined;
  if (!payload) return errorResponse("order payload is required");
  // Golden rule: reject early (same codes as create_paid_order) so nobody sees a price they can't pay.
  const gate = await venueOrderGate(userClient, payload.business_id, payload.order_type, finiteCoord(payload.lat), finiteCoord(payload.lng));
  if (gate) return jsonResponse({ error: gate.message, code: gate.code }, 403);
  // Closed venue (migration 257): the app may enter the chat, but it cannot order. Before pricing, so nobody sees a price they can't pay.
  if (await venueIsClosed(getAdminClient(), payload.business_id)) return jsonResponse({ error: "venue_closed", code: "venue_closed" }, 409);
  const q = await buildQuote(getAdminClient(), payload);
  if (q instanceof Response) return q;

  const lines = q.items.map((it, idx) => ({
    menu_item_id: it.menu_item_id,
    name: q.names[idx],
    qty: it.qty,
    unit_cents: q.lineUnitCents[idx],
    line_cents: q.lineUnitCents[idx] * it.qty,
    options: q.resolvedOptions[idx],
  }));
  const quote_hash = await computeQuoteHash({
    businessId: q.businessId,
    lines,
    taxCents: q.taxCents,
    tipCents: q.tipCents,
    totalCents: q.totalCents,
  });

  return jsonResponse({
    lines,
    subtotal_cents: q.subtotalCents,
    tax_cents: q.taxCents,
    tax_rate: q.taxRate,
    tax_source: q.taxSource,
    tip_cents: q.tipCents,
    total_cents: q.totalCents,
    quote_hash,
  });
}

/**
 * authUserId: JWT-verified caller identity from Deno.serve — never use body.user_id
 * for authentication or DB lookups. body.user_id is kept as a trace field only.
 */
async function handleCreatePaymentIntent(body: Record<string, unknown>, authUserId: string, userClient: UserClient): Promise<Response> {
  const payload = body.order as OrderPayload | undefined;
  if (!payload) return errorResponse("order payload is required");
  // Golden rule (account flow: the account's venue presence counts, coordinates are the fallback).
  const venueLat = finiteCoord(payload.lat);
  const venueLng = finiteCoord(payload.lng);
  const { gate, inside: insideVenue } = await venueOrderCheck(userClient, payload.business_id, payload.order_type, venueLat, venueLng);
  if (gate) return jsonResponse({ error: gate.message, code: gate.code }, 403);
  // Closed venue (migration 257): 409 before anything is created in Stripe.
  if (await venueIsClosed(getAdminClient(), payload.business_id)) return jsonResponse({ error: "venue_closed", code: "venue_closed" }, 409);

  const { business_id, room_id, order_type, gift_recipient_id, promo_code, special_instructions, table_label } = payload;
  // Sanitize free-text table label (never trust the client; Stripe metadata is length-capped).
  const tableLabel = typeof table_label === "string"
    ? table_label.trim().slice(0, 40) || null
    : null;

  // C2: optional table QR token. Resolved SERVER-SIDE below (never trust a
  // client-supplied table_id). The client only sends the opaque token.
  const tableQrToken = typeof payload.table_qr_token === "string"
    ? payload.table_qr_token.trim() || null
    : null;

  // Optional guest contact (receipt / refund). Sanitised; never trusted raw.
  const rawEmail = typeof body.contact_email === "string" ? body.contact_email.trim() : "";
  const rawPhone = typeof body.contact_phone === "string" ? body.contact_phone.trim() : "";
  const rawName = typeof body.contact_name === "string" ? body.contact_name.trim() : "";
  const contactEmail = rawEmail ? rawEmail.slice(0, 120) : null;
  const contactPhone = rawPhone ? rawPhone.slice(0, 30) : null;
  // Name the order is served under (C3'): guest input, or the profile name. Same
  // path as email/phone → metadata → webhook → orders.contact_name (max 60).
  const contactName = rawName ? rawName.slice(0, 60) : null;

  // Retain client's user_id as trace for debugging; never used for auth or DB ops.
  const traceUserId = typeof payload.user_id === "string" ? payload.user_id : authUserId;

  const db = getAdminClient();

  // ── Re-price everything server-side (items, tax, tip, total) ──────────────
  const q = await buildQuote(db, payload);
  if (q instanceof Response) return q;
  const {
    items, lineUnitCents, resolvedOptions,
    subtotalCents: serverSubtotalCents, taxCents: serverTaxCents,
    tipCents: clientTipCents, discountCents: serverDiscountCents, totalCents: serverTotalCents,
  } = q;
  const stripeAccountId = q.business.stripe_account_id;

  // The total the customer SAW (from quote_order). If prices, availability or tax changed
  // in between, do NOT charge: the app re-quotes and asks again.
  const expectedRaw = body.expected_total_cents ?? (payload as unknown as Record<string, unknown>).expected_total_cents;
  if (typeof expectedRaw === "number" && expectedRaw !== serverTotalCents) {
    return jsonResponse(
      { error: "The total changed", code: "TOTAL_CHANGED", serverTotalCents, breakdown: quoteBreakdown(q) },
      409,
    );
  }

  const stripe = getStripe();

  // ── Fetch authenticated user (for Stripe customer) ────────────────────────
  const { data: user, error: userErr } = await db
    .from("users")
    .select("id, display_name, stripe_customer_id")
    .eq("id", authUserId)
    .maybeSingle();
  if (userErr) return errorResponse(`DB error: ${userErr.message}`, 500);
  if (!user) return errorResponse("User not found", 404);

  let customerId = user.stripe_customer_id as string | null;
  if (!customerId) {
    const customer = await stripe.customers.create({
      email: await userEmail(db, authUserId),
      name: user.display_name ?? undefined,
      metadata: { supabase_user_id: authUserId },
    });
    customerId = customer.id;
    await db.from("users").update({ stripe_customer_id: customerId }).eq("id", authUserId);
  }

  // ── Build metadata with server-calculated values ───────────────────────────
  // stripe-webhook creates the order from pending_order_carts (below); metadata only
  // carries the order header. item `p` is the DB line unit (base + modifiers).
  const itemsMeta = JSON.stringify(
    items.map((it, idx) => ({
      m: it.menu_item_id,
      q: it.qty,
      p: lineUnitCents[idx], // DB base + DB modifiers, not client
      ...(it.options ? { o: it.options } : {}),
      ...(it.special_instructions ? { s: it.special_instructions } : {}),
    })),
  );

  // C2: resolve the table QR token SERVER-SIDE. The client sends only the opaque
  // token; we look up the table and REQUIRE it to belong to THIS business (a
  // cross-business token is rejected — otherwise a customer could attach their
  // order to another venue's table). Unknown/inactive token → ignored (order
  // proceeds with no table). NEVER trust a client-supplied table_id.
  let resolvedTableId: string | null = null;
  if (tableQrToken) {
    const { data: tableRow, error: tableErr } = await db
      .from("tables")
      .select("id, business_id")
      .eq("qr_token", tableQrToken)
      .eq("is_active", true)
      .maybeSingle();
    if (tableErr) {
      console.error("[payments] table_qr_token lookup failed:", tableErr.message);
    } else if (!tableRow) {
      console.warn("[payments] table_qr_token not found or inactive — order has no table");
    } else if (tableRow.business_id !== business_id) {
      return errorResponse("La mesa no pertenece a este negocio", 400);
    } else {
      resolvedTableId = tableRow.id as string;
    }
  }

  const metadata: Record<string, string> = {
    business_id,
    user_id:        authUserId,                       // JWT-verified
    order_type,
    subtotal_cents: String(serverSubtotalCents),       // server-recalculated
    tax_cents:      String(serverTaxCents),            // server-recalculated
    tip_cents:      String(clientTipCents),            // client-supplied, validated
    discount_cents: String(serverDiscountCents),       // always "0" (no discounts)
    total_cents:    String(serverTotalCents),          // server-recalculated
    items:          itemsMeta.slice(0, 490),
  };
  if (room_id)             metadata.room_id = room_id;
  if (gift_recipient_id)   metadata.gift_recipient_id = gift_recipient_id;
  if (promo_code)          metadata.promo_code = promo_code;
  if (special_instructions) metadata.special_instructions = special_instructions.slice(0, 490);
  if (tableLabel)           metadata.table_label = tableLabel;
  if (resolvedTableId)      metadata.table_id = resolvedTableId;
  // The customer's coordinates are NOT copied to Stripe (a third party). Only the database's verdict travels, as a
  // boolean string, for traceability (the rule itself was applied here, before charging).
  metadata.inside_venue = insideVenue ? "true" : "false";
  if (contactEmail)         metadata.contact_email = contactEmail;
  if (contactPhone)         metadata.contact_phone = contactPhone;
  if (contactName)          metadata.contact_name = contactName;
  if (itemsMeta.length > 490) metadata.items_overflow = "1";
  // Only logged when body.user_id differs from JWT — aids debugging.
  if (traceUserId !== authUserId) metadata.client_user_id = traceUserId;

  // ── Idempotency key ────────────────────────────────────────────────────────
  // The app sends ONE key per quote (q_<quote_hash>), so a retry of the same order
  // reuses the same PaymentIntent. We namespace it with the JWT-verified user so one
  // client can't collide with another's key.
  const rawKey = typeof body.idempotency_key === "string" ? body.idempotency_key.trim() : "";
  const safeKey = /^[A-Za-z0-9_-]{8,64}$/.test(rawKey) ? rawKey : null;
  const idempotencyKey = `pi:${authUserId}:${safeKey ?? crypto.randomUUID()}`;

  // ── Create PaymentIntent ───────────────────────────────────────────────────
  const ephemeralKey = await stripe.ephemeralKeys.create(
    { customer: customerId },
    { apiVersion: "2024-06-20" },
  );

  // Destination-charge routing via the shared helper (stripeAccountId is set —
  // businessChargeGate guaranteed it in buildQuote). amount is the SERVER total.
  const piParams = buildConnectPiParams({
    amountCents: serverTotalCents, // server-calculated; client total_cents is ignored
    currency: "usd",
    metadata,
    stripeAccountId: stripeAccountId as string,
    customer: customerId,
    receiptEmail: contactEmail, // guest receipt when a contact email is given
  });

  const paymentIntent = await stripe.paymentIntents.create(piParams, { idempotencyKey });
  const publishableKey = Deno.env.get("EXPO_PUBLIC_STRIPE_PK") ?? "";

  // Persist the SERVER-RESOLVED cart keyed by the PaymentIntent. stripe-webhook builds the
  // order from THIS row (Stripe metadata is size-capped), so a failure here must stop the
  // payment: cancel the intent we just made and answer 500.
  const { error: cartErr } = await db.from("pending_order_carts").upsert({
    payment_intent_id: paymentIntent.id,
    business_id,
    user_id: authUserId,
    items: items.map((it, idx) => ({
      menu_item_id: it.menu_item_id,
      qty: it.qty,
      price_cents: lineUnitCents[idx],          // server-priced
      options: resolvedOptions[idx],            // server-verified labels
      special_instructions: it.special_instructions ?? null,
    })),
  });
  if (cartErr) {
    console.error("[payments] failed to persist pending cart:", cartErr.message, "pi:", paymentIntent.id);
    try {
      await stripe.paymentIntents.cancel(paymentIntent.id);
    } catch (cancelErr) {
      console.error("[payments] could not cancel PaymentIntent after cart failure:", paymentIntent.id, cancelErr);
    }
    return errorResponse("Could not save the order. Please try again.", 500);
  }

  return jsonResponse({
    clientSecret:   paymentIntent.client_secret,
    ephemeralKey:   ephemeralKey.secret,
    customer:       customerId,
    publishableKey,
    serverTotalCents,
    serverBreakdown: quoteBreakdown(q),
  });
}

// FIX #7: operates on the JWT-verified caller (authUserId); body.user_id is ignored.
async function handleCreateSetupIntent(authUserId: string): Promise<Response> {
  const db = getAdminClient();
  const stripe = getStripe();
  const { data: user, error: userErr } = await db.from("users").select("id, display_name, stripe_customer_id").eq("id", authUserId).maybeSingle();
  if (userErr) return errorResponse(`DB error: ${userErr.message}`, 500);
  if (!user) return errorResponse("User not found", 404);
  let customerId = user.stripe_customer_id as string | null;
  if (!customerId) {
    const customer = await stripe.customers.create({ email: await userEmail(db, authUserId), name: user.display_name ?? undefined, metadata: { supabase_user_id: authUserId } });
    customerId = customer.id;
    await db.from("users").update({ stripe_customer_id: customerId }).eq("id", authUserId);
  }
  const setupIntent = await stripe.setupIntents.create({ customer: customerId, automatic_payment_methods: { enabled: true }, metadata: { supabase_user_id: authUserId } });
  const ephemeralKey = await stripe.ephemeralKeys.create({ customer: customerId }, { apiVersion: "2024-06-20" });
  const publishableKey = Deno.env.get("EXPO_PUBLIC_STRIPE_PK") ?? "";
  return jsonResponse({ clientSecret: setupIntent.client_secret, ephemeralKey: ephemeralKey.secret, customer: customerId, publishableKey });
}

/**
 * create_waiter_order — a waiter takes an order at a table. NO payment involved.
 *
 * This is the inverse of the customer flow: the order is created UNPAID (paid_at
 * NULL) and goes straight to the kitchen (status 'confirmed'). It does NOT count
 * as revenue until it's collected — that's the whole point of splitting paid_at
 * from status (078). No Stripe, no tip, no discount: those belong to checkout.
 *
 * Prices come from priceLinesFromDb — the SAME calculator the payment flow uses.
 * Any amount sent by the client is ignored.
 */
async function handleCreateWaiterOrder(
  body: Record<string, unknown>,
  authUserId: string,
  userClient: UserClient,
): Promise<Response> {
  const tabId = typeof body.tab_id === "string" ? body.tab_id : null;
  if (!tabId) return errorResponse("tab_id is required");

  const rawItems = Array.isArray(body.items) ? body.items : null;
  if (!rawItems || rawItems.length === 0) return errorResponse("Cart is empty");

  // ── Validate line structure BEFORE any DB call ────────────────────────────
  interface WaiterLine extends PriceableItem { special_instructions?: string | null; seat?: number | null }
  const items: WaiterLine[] = [];
  for (const raw of rawItems as Record<string, unknown>[]) {
    const menuItemId = typeof raw.menu_item_id === "string" ? raw.menu_item_id : "";
    if (!menuItemId) return errorResponse("Each item must have a menu_item_id");
    const qty = raw.qty;
    if (!Number.isInteger(qty) || (qty as number) < 1) {
      return errorResponse(`Invalid qty for item ${menuItemId}`);
    }
    // seat: null, or an integer 1..50 (matches the order_items_seat_range CHECK).
    let seat: number | null = null;
    if (raw.seat !== null && raw.seat !== undefined) {
      if (!Number.isInteger(raw.seat) || (raw.seat as number) < 1 || (raw.seat as number) > 50) {
        return errorResponse(`Invalid seat for item ${menuItemId} (must be 1–50)`);
      }
      seat = raw.seat as number;
    }
    items.push({
      menu_item_id: menuItemId,
      qty: qty as number,
      options: (raw.options ?? {}) as Record<string, unknown>,
      special_instructions: typeof raw.special_instructions === "string"
        ? raw.special_instructions.trim().slice(0, 500) || null
        : null,
      seat,
    });
  }

  const db = getAdminClient();

  // ── Guard 2: the tab must exist and still be open ─────────────────────────
  const { data: tab, error: tabErr } = await db
    .from("table_tabs")
    .select("id, business_id, table_id, status")
    .eq("id", tabId)
    .maybeSingle();
  if (tabErr) return errorResponse(`DB error: ${tabErr.message}`, 500);
  if (!tab) return errorResponse("Tab not found", 404);
  if (tab.status !== "open") return errorResponse("Esa cuenta ya está cerrada", 400);

  // ── Guard 3: the caller must be the waiter OF THAT TABLE ──────────────────
  // Asked through the CALLER's client, so is_waiter_of_table() sees the caller's
  // auth.uid(). Calling it with the admin client would evaluate it for the service
  // role and check nothing at all.
  const { data: isWaiter, error: waiterErr } = await userClient.rpc("is_waiter_of_table", {
    p_table_id: tab.table_id,
  });
  if (waiterErr) return errorResponse(`DB error: ${waiterErr.message}`, 500);
  if (isWaiter !== true) return errorResponse("Esta mesa no está asignada a ti", 403);

  // ── Guard 4 + pricing: items must belong to the TAB's business ────────────
  // priceLinesFromDb enforces the business match (and availability) per line.
  const priced = await priceLinesFromDb(db, tab.business_id as string, items);
  if ("error" in priced) return errorResponse(priced.error, priced.status ?? 400);
  const { lineUnitCents, resolvedOptions, subtotalCents } = priced;

  // Tax: the same single rule as the payment flow (business → state table → none). No tip, no discount.
  const tax = await getEffectiveTaxRate(db, tab.business_id as string);
  if ("error" in tax) return errorResponse(tax.error, 500);
  const taxCents = computeTaxCents(subtotalCents, tax.rate);
  const totalCents = subtotalCents + taxCents;

  // ── Write: order first, then its items ────────────────────────────────────
  // paid_at stays NULL — the kitchen sees this order, the sales calendar does not.
  const { data: order, error: orderErr } = await db
    .from("orders")
    .insert({
      business_id: tab.business_id,
      user_id: null,              // a waiter order has no customer
      taken_by: authUserId,       // the employee who took it (audit / "my sales")
      tab_id: tab.id,
      table_id: tab.table_id,
      status: "confirmed",        // kitchen can start
      status_updated_at: new Date().toISOString(),
      paid_at: null,              // NOT a sale until it's collected
      order_type: "table",
      subtotal_cents: subtotalCents,
      tax_cents: taxCents,
      tip_cents: 0,
      discount_cents: 0,
      total_cents: totalCents,
      stripe_pi_id: null,
    })
    .select("id")
    .single();
  if (orderErr) return errorResponse(`Could not create order: ${orderErr.message}`, 500);
  const orderId = (order as { id: string }).id;

  // item_status 'pending' — a dish is never born 'preparing' (D-63: that would leave no edit window). Same initial value the stripe-webhook writes.
  const itemRows = items.map((it, idx) => ({
    order_id: orderId,
    menu_item_id: it.menu_item_id,
    qty: it.qty,
    price_cents: lineUnitCents[idx],     // server-priced, never the client's
    options: resolvedOptions[idx],       // server-verified labels
    special_instructions: it.special_instructions ?? null,
    seat: it.seat ?? null,
    item_status: "pending",
  }));

  const { error: itemsErr } = await db.from("order_items").insert(itemRows);
  if (itemsErr) {
    // No transaction spans two PostgREST calls, so an items failure would leave an
    // order with no lines — a ghost ticket in the kitchen and a wrong tab total.
    // Compensate by deleting the order we just created, then report the failure.
    const { error: rollbackErr } = await db.from("orders").delete().eq("id", orderId);
    if (rollbackErr) {
      console.error(
        `[payments] create_waiter_order: items insert failed AND rollback failed for order ${orderId}:`,
        rollbackErr,
      );
    }
    return errorResponse(`Could not create order items: ${itemsErr.message}`, 500);
  }

  return jsonResponse({
    order_id: orderId,
    subtotal_cents: subtotalCents,
    tax_cents: taxCents,
    total_cents: totalCents,
    items: items.map((it, idx) => ({
      menu_item_id: it.menu_item_id,
      qty: it.qty,
      seat: it.seat ?? null,
      unit_price_cents: lineUnitCents[idx],
      line_total_cents: lineUnitCents[idx] * it.qty,
      options: resolvedOptions[idx],
    })),
  });
}

/**
 * update_waiter_order_item — edit ONE dish of a waiter order while the kitchen
 * hasn't started it (K1d, rule D-63).
 *
 * The lock is at ORDER level: if ANY dish of the order is 'preparing' or 'ready',
 * the whole ticket is frozen — including the dishes still pending. Changing a
 * ticket the kitchen is already working on is how wrong plates reach a table.
 *
 * Pricing: the edited line is re-priced by priceLinesFromDb — the SAME calculator
 * used to create the order. Untouched lines keep their stored price_cents, which
 * the server already set when they were created; re-pricing them would silently
 * rewrite history if the menu price changed since the order was taken. Tax goes
 * through computeTaxCents so the rounding can't drift.
 *
 * Removing the LAST dish CANCELS the order (status='cancelled', totals 0). It is
 * never deleted — the audit trail (who took it, what happened) has to survive.
 */
async function handleUpdateWaiterOrderItem(
  body: Record<string, unknown>,
  authUserId: string,
  userClient: UserClient,
): Promise<Response> {
  const orderItemId = typeof body.order_item_id === "string" ? body.order_item_id : null;
  if (!orderItemId) return errorResponse("order_item_id is required");

  const remove = body.remove === true;
  // qty/options are ignored entirely when removing.
  let qty: number | null = null;
  if (!remove && body.qty !== undefined && body.qty !== null) {
    if (!Number.isInteger(body.qty) || (body.qty as number) < 1) {
      return errorResponse("qty must be an integer >= 1");
    }
    qty = body.qty as number;
  }
  const newOptions = !remove && body.options && typeof body.options === "object"
    ? (body.options as Record<string, unknown>)
    : null;
  if (!remove && qty === null && newOptions === null) {
    return errorResponse("Nothing to update: send qty, options or remove");
  }

  const db = getAdminClient();

  // ── Guard 2: the line and its order must exist ────────────────────────────
  const { data: line, error: lineErr } = await db
    .from("order_items")
    .select("id, order_id, menu_item_id, qty, price_cents, item_status")
    .eq("id", orderItemId)
    .maybeSingle();
  if (lineErr) return errorResponse(`DB error: ${lineErr.message}`, 500);
  if (!line) return errorResponse("Order item not found", 404);

  const { data: order, error: orderErr } = await db
    .from("orders")
    .select("id, business_id, status, paid_at, tip_cents, discount_cents")
    .eq("id", line.order_id)
    .maybeSingle();
  if (orderErr) return errorResponse(`DB error: ${orderErr.message}`, 500);
  if (!order) return errorResponse("Order not found", 404);

  // ── Guard 3: permission, asked AS THE CALLER ──────────────────────────────
  // is_employee_of_business reads auth.uid(), so it must go through the caller's
  // client; with the admin client it would answer for the service role and check
  // nothing. Ownership is compared against the JWT-verified authUserId.
  const { data: isEmployee, error: empErr } = await userClient.rpc("is_employee_of_business", {
    p_business_id: order.business_id,
  });
  if (empErr) return errorResponse(`DB error: ${empErr.message}`, 500);
  let allowed = isEmployee === true;
  if (!allowed) {
    const { data: biz } = await db
      .from("businesses")
      .select("owner_id")
      .eq("id", order.business_id)
      .maybeSingle();
    allowed = (biz as { owner_id?: string } | null)?.owner_id === authUserId;
  }
  if (!allowed) return errorResponse("No puedes editar los pedidos de este negocio", 403);

  // ── Guard 5: administrative/terminal states are not editable ──────────────
  if (["cancelled", "delivered", "refunded"].includes(order.status as string)) {
    return errorResponse("Este pedido ya está cerrado y no se puede editar", 409);
  }
  // NOT in the brief, added deliberately: a PAID order's total is already charged
  // in Stripe. Editing it would desync the DB from the real charge.
  if (order.paid_at != null) {
    return errorResponse("Este pedido ya está pagado; no se puede editar", 409);
  }

  // ── Guard 4: the D-63 ORDER-level lock ────────────────────────────────────
  const { data: siblings, error: sibErr } = await db
    .from("order_items")
    .select("id, qty, price_cents, item_status")
    .eq("order_id", order.id);
  if (sibErr) return errorResponse(`DB error: ${sibErr.message}`, 500);
  const started = (siblings ?? []).filter(
    (s) => s.item_status === "preparing" || s.item_status === "ready",
  );
  if (started.length > 0) {
    return errorResponse("La cocina ya empezó este pedido y no se puede modificar", 409);
  }

  // ── Effect ────────────────────────────────────────────────────────────────
  if (remove) {
    const { error: delErr } = await db.from("order_items").delete().eq("id", orderItemId);
    if (delErr) return errorResponse(`Could not remove the dish: ${delErr.message}`, 500);
  } else {
    // Re-price the edited line with THE calculator. Client amounts are ignored:
    // priceLinesFromDb only reads ids/qty/option selections.
    const priced = await priceLinesFromDb(db, order.business_id as string, [
      {
        menu_item_id: line.menu_item_id as string,
        qty: qty ?? (line.qty as number),
        options: (newOptions ?? {}) as Record<string, unknown>,
      },
    ]);
    if ("error" in priced) return errorResponse(priced.error, priced.status ?? 400);

    const patch: Record<string, unknown> = { price_cents: priced.lineUnitCents[0] };
    if (qty !== null) patch.qty = qty;
    if (newOptions !== null) patch.options = priced.resolvedOptions[0];

    const { error: updErr } = await db.from("order_items").update(patch).eq("id", orderItemId);
    if (updErr) return errorResponse(`Could not update the dish: ${updErr.message}`, 500);
  }

  // ── Re-sum the order from its CURRENT lines ───────────────────────────────
  const { data: freshLines, error: freshErr } = await db
    .from("order_items")
    .select("id, menu_item_id, qty, price_cents, options, seat, item_status")
    .eq("order_id", order.id);
  if (freshErr) return errorResponse(`DB error: ${freshErr.message}`, 500);
  const lines = freshLines ?? [];

  const tax = await getEffectiveTaxRate(db, order.business_id as string);
  if ("error" in tax) return errorResponse(tax.error, 500);
  const taxRate = tax.rate;

  let subtotalCents = 0;
  for (const l of lines) subtotalCents += (l.price_cents as number) * (l.qty as number);
  let taxCents = computeTaxCents(subtotalCents, taxRate);
  const tip = (order.tip_cents as number) ?? 0;
  const discount = (order.discount_cents as number) ?? 0;
  let totalCents = subtotalCents + taxCents + tip - discount;

  // Last dish removed → CANCEL the order (never delete it: the audit trail of who
  // took it and what happened has to survive).
  const emptied = lines.length === 0;
  const patch: Record<string, unknown> = emptied
    ? {
        status: "cancelled",
        status_updated_at: new Date().toISOString(),
        subtotal_cents: 0,
        tax_cents: 0,
        total_cents: 0,
      }
    : { subtotal_cents: subtotalCents, tax_cents: taxCents, total_cents: totalCents };
  if (emptied) {
    subtotalCents = 0;
    taxCents = 0;
    totalCents = 0;
  }

  const { error: ordUpdErr } = await db.from("orders").update(patch).eq("id", order.id);
  if (ordUpdErr) return errorResponse(`Could not update the order: ${ordUpdErr.message}`, 500);

  return jsonResponse({
    order_id: order.id,
    removed: remove,
    cancelled: emptied,
    subtotal_cents: subtotalCents,
    tax_cents: taxCents,
    total_cents: totalCents,
    items: lines.map((l) => ({
      order_item_id: l.id,
      menu_item_id: l.menu_item_id,
      qty: l.qty,
      seat: l.seat ?? null,
      unit_price_cents: l.price_cents,
      line_total_cents: (l.price_cents as number) * (l.qty as number),
      options: l.options,
      item_status: l.item_status,
    })),
  });
}

/**
 * create_tab_payment — a WAITER starts settling a tab from the terminal.
 *
 * The amount is taken from tab_amount_due (SERVER), never the client. For 'card'
 * it just opens a pending tab_payments row and hands back the pay_token/URL — the
 * PaymentIntent is created later by the public /pay page (tab-pay EF), when the
 * customer actually pays. For 'cash' it records the payment and settles the tab
 * immediately (simple cash for this batch; the till/cash-drawer is a later one).
 */
async function handleCreateTabPayment(
  body: Record<string, unknown>,
  authUserId: string,
  userClient: UserClient,
): Promise<Response> {
  const tabId = typeof body.tab_id === "string" ? body.tab_id : null;
  if (!tabId) return errorResponse("tab_id is required");
  const method = body.method === "card" || body.method === "cash" ? body.method : null;
  if (!method) return errorResponse("method must be 'card' or 'cash'");

  // Optional waiter-entered tip; default 0. Only trusted from the waiter here.
  let tipCents = 0;
  if (body.tip_cents !== undefined && body.tip_cents !== null) {
    if (!Number.isInteger(body.tip_cents) || (body.tip_cents as number) < 0) {
      return errorResponse("tip_cents must be a non-negative integer");
    }
    tipCents = body.tip_cents as number;
  }

  const db = getAdminClient();

  // Tab must exist and be open.
  const { data: tab, error: tabErr } = await db
    .from("table_tabs")
    .select("id, business_id, status")
    .eq("id", tabId)
    .maybeSingle();
  if (tabErr) return errorResponse(`DB error: ${tabErr.message}`, 500);
  if (!tab) return errorResponse("Tab not found", 404);
  if (tab.status !== "open") return errorResponse("Esa cuenta ya está cerrada", 400);

  // Amount from the SERVER, AS THE CALLER: tab_amount_due enforces the permission
  // (employee/owner/admin) and returns the sum of unpaid orders. Client amounts
  // are never read.
  const { data: due, error: dueErr } = await userClient.rpc("tab_amount_due", { p_tab_id: tabId });
  if (dueErr) {
    if (dueErr.message.includes("NOT_ALLOWED")) {
      return errorResponse("No puedes cobrar en esta mesa", 403);
    }
    return errorResponse(`DB error: ${dueErr.message}`, 500);
  }
  const amountCents = (due as { amount_cents?: number } | null)?.amount_cents ?? 0;
  if (amountCents <= 0) return errorResponse("No hay nada que cobrar en esta cuenta", 400);

  if (method === "cash") {
    // Record the cash payment and settle atomically (084).
    const { data: row, error: insErr } = await db
      .from("tab_payments")
      .insert({
        tab_id: tabId,
        amount_cents: amountCents,
        tip_cents: tipCents,
        method: "cash",
        status: "pending",       // settle_tab_payment flips it to 'succeeded'
        taken_by: authUserId,
      })
      .select("id, pay_token")
      .single();
    if (insErr) return errorResponse(`Could not create the payment: ${insErr.message}`, 500);

    const { error: settleErr } = await db.rpc("settle_tab_payment", {
      p_tab_payment_id: (row as { id: string }).id,
    });
    if (settleErr) {
      // The payment row exists but didn't settle — leave it 'pending' (not a lie),
      // report the failure. Nothing was marked paid.
      return errorResponse(`Could not settle the tab: ${settleErr.message}`, 500);
    }

    return jsonResponse({
      tab_payment_id: (row as { id: string }).id,
      method: "cash",
      status: "succeeded",
      amount_cents: amountCents,
      tip_cents: tipCents,
    });
  }

  // method === 'card': open a pending payment; the PI is created by the public page.
  const { data: row, error: insErr } = await db
    .from("tab_payments")
    .insert({
      tab_id: tabId,
      amount_cents: amountCents,
      tip_cents: tipCents,
      method: "card",
      status: "pending",
      taken_by: authUserId,
    })
    .select("id, pay_token")
    .single();
  if (insErr) return errorResponse(`Could not create the payment: ${insErr.message}`, 500);

  const payToken = (row as { pay_token: string }).pay_token;
  // PUBLIC_WEB_URL is the site origin (e.g. https://jchat.app). The path is stable.
  const base = (Deno.env.get("PUBLIC_WEB_URL") ?? "").replace(/\/+$/, "");
  const payUrl = base ? `${base}/pay/${payToken}` : `/pay/${payToken}`;

  return jsonResponse({
    tab_payment_id: (row as { id: string }).id,
    method: "card",
    status: "pending",
    pay_token: payToken,
    pay_url: payUrl,
    amount_cents: amountCents,
    tip_cents: tipCents,
  });
}

// ── gift_hold ────────────────────────────────────────────────────────────────
// Gift between users inside a venue (migration 202). The sender's card is only HELD here
// (capture_method 'manual'); it is captured by the gift-worker when the recipient accepts and
// cancelled when they decline / the offer expires. Everything below is decided by the SERVER:
//   • the offer must belong to the authenticated caller and be a 'draft' (a retry is allowed only
//     while the previous, still-unconfirmed PaymentIntent of the SAME offer exists);
//   • gift_available (both present in the venue, no block) must still be true, asked AS THE CALLER;
//   • the amount is re-priced from gift_offers.items + pricing.ts — no amount comes from the client;
//   • the Stripe idempotency key is derived from the offer id.
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

async function handleGiftHold(body: Record<string, unknown>, authUserId: string, userClient: UserClient): Promise<Response> {
  const offerId = typeof body.gift_offer_id === "string" ? body.gift_offer_id.trim() : "";
  if (!UUID_RE.test(offerId)) return errorResponse("gift_offer_id is required");

  const db = getAdminClient();
  const { data: offer, error: offerErr } = await db
    .from("gift_offers")
    .select("id, business_id, from_user_id, to_user_id, items, status, stripe_pi_id, payment_failures")
    .eq("id", offerId)
    .maybeSingle();
  if (offerErr) return errorResponse(`DB error: ${offerErr.message}`, 500);
  // Not found and "not yours" look the same: nothing about other people's offers is revealed.
  if (!offer || offer.from_user_id !== authUserId) return jsonResponse({ error: "gift_not_found", code: "gift_not_found" }, 404);

  const stripe = getStripe();
  const { data: user, error: userErr } = await db
    .from("users")
    .select("id, display_name, stripe_customer_id")
    .eq("id", authUserId)
    .maybeSingle();
  if (userErr) return errorResponse(`DB error: ${userErr.message}`, 500);
  if (!user) return errorResponse("User not found", 404);

  let customerId = user.stripe_customer_id as string | null;
  if (!customerId) {
    const customer = await stripe.customers.create({
      email: await userEmail(db, authUserId),
      name: user.display_name ?? undefined,
      metadata: { supabase_user_id: authUserId },
    });
    customerId = customer.id;
    await db.from("users").update({ stripe_customer_id: customerId }).eq("id", authUserId);
  }

  const publishableKey = Deno.env.get("EXPO_PUBLIC_STRIPE_PK") ?? "";

  // Retry of the SAME offer: the PaymentIntent already exists. Reuse it only while it can still be
  // confirmed; its amount was fixed by the server when it was created.
  if (offer.status === "awaiting_payment" && offer.stripe_pi_id) {
    const existing = await stripe.paymentIntents.retrieve(offer.stripe_pi_id as string);
    const reusable = ["requires_payment_method", "requires_confirmation", "requires_action"].includes(existing.status);
    if (!reusable || existing.metadata?.gift_offer_id !== offerId || existing.metadata?.user_id !== authUserId) {
      return jsonResponse({ error: "gift_not_open", code: "gift_not_open" }, 409);
    }
    const ephemeral = await stripe.ephemeralKeys.create({ customer: customerId }, { apiVersion: "2024-06-20" });
    return jsonResponse({
      clientSecret: existing.client_secret,
      ephemeralKey: ephemeral.secret,
      customer: customerId,
      publishableKey,
      serverTotalCents: existing.amount,
      // Refusals the server already counted for this offer (migration 242): the page starts its "N attempts left" from it.
      paymentFailures: Number(offer.payment_failures ?? 0),
    });
  }
  if (offer.status !== "draft") return jsonResponse({ error: "gift_not_open", code: "gift_not_open" }, 409);

  // Both people must still be present in the venue (and not blocked), asked as the caller.
  const { data: available, error: availErr } = await userClient.rpc("gift_available", {
    p_business_id: offer.business_id,
    p_other_user_id: offer.to_user_id,
  });
  if (availErr || available !== true) return jsonResponse({ error: "gift_unavailable", code: "gift_unavailable" }, 403);

  // ── Business gate + re-pricing from the stored offer (never from the client) ──
  const { data: business, error: bizErr } = await db
    .from("businesses")
    .select("id, stripe_account_id, status, stripe_charges_enabled")
    .eq("id", offer.business_id)
    .maybeSingle();
  if (bizErr) return errorResponse(`DB error: ${bizErr.message}`, 500);
  if (!business) return errorResponse("Business not found", 404);
  const chargeGate = businessChargeGate(business as {
    stripe_account_id: string | null;
    status: string | null;
    stripe_charges_enabled: boolean | null;
  });
  if (chargeGate) return jsonResponse({ error: chargeGate.error, ...(chargeGate.code ? { code: chargeGate.code } : {}) }, chargeGate.status);

  const rawItems = Array.isArray(offer.items) ? (offer.items as { menu_item_id?: unknown; qty?: unknown }[]) : [];
  const items: PriceableItem[] = rawItems.map((it) => ({
    menu_item_id: String(it.menu_item_id ?? ""),
    qty: Number(it.qty),
  }));
  if (items.length === 0 || items.some((it) => !it.menu_item_id || !Number.isInteger(it.qty) || it.qty < 1)) {
    return jsonResponse({ error: "invalid_items", code: "invalid_items" }, 400);
  }
  const priced = await priceLinesFromDb(db, offer.business_id as string, items);
  if ("error" in priced) return jsonResponse({ error: priced.error }, priced.status ?? 400);
  const tax = await getEffectiveTaxRate(db, offer.business_id as string);
  if ("error" in tax) return errorResponse(tax.error, 500);
  const subtotalCents = priced.subtotalCents;
  const taxCents = computeTaxCents(subtotalCents, tax.rate);
  const totalCents = subtotalCents + taxCents; // no tip on gifts
  if (totalCents < 50) return errorResponse("Total is below Stripe minimum ($0.50)");

  const metadata: Record<string, string> = {
    payment_kind: "gift",
    gift_offer_id: offerId,
    business_id: offer.business_id as string,
    user_id: authUserId, // the giver (JWT-verified)
    gift_recipient_id: offer.to_user_id as string,
    order_type: "gift",
    subtotal_cents: String(subtotalCents),
    tax_cents: String(taxCents),
    tip_cents: "0",
    discount_cents: "0",
    total_cents: String(totalCents),
  };

  const ephemeralKey = await stripe.ephemeralKeys.create({ customer: customerId }, { apiVersion: "2024-06-20" });
  // A gift is CARD ONLY: the hold is a manual-capture authorization the gift-worker captures or releases, which bank debits and
  // redirect wallets (Cash App Pay, Klarna...) cannot honor in the 15-minute window. buildConnectPiParams (shared with the order
  // checkout, where every method is welcome) asks for automatic_payment_methods; Stripe refuses that together with
  // payment_method_types, so it is dropped HERE only. Apple Pay / Google Pay are the `card` type and keep working.
  const { automatic_payment_methods: _automatic, ...connectParams } = buildConnectPiParams({
    amountCents: totalCents,
    currency: "usd",
    metadata,
    stripeAccountId: business.stripe_account_id as string,
    customer: customerId,
  });
  const piParams = {
    ...connectParams,
    payment_method_types: ["card"],
    capture_method: "manual" as const, // HOLD only: captured by gift-worker on accept
  };
  let paymentIntent: Stripe.PaymentIntent;
  try {
    paymentIntent = await stripe.paymentIntents.create(piParams, { idempotencyKey: `gift:${offerId}` });
  } catch (err) {
    // Same offer, different parameters (e.g. the tax rate changed after a failed first attempt).
    if ((err as { type?: string })?.type === "StripeIdempotencyError") {
      return jsonResponse({ error: "gift_retry_later", code: "gift_retry_later" }, 409);
    }
    throw err;
  }

  // The server-priced cart, keyed by the PaymentIntent: stripe-webhook builds the order from it.
  const { error: cartErr } = await db.from("pending_order_carts").upsert({
    payment_intent_id: paymentIntent.id,
    business_id: offer.business_id,
    user_id: authUserId,
    items: items.map((it, idx) => ({
      menu_item_id: it.menu_item_id,
      qty: it.qty,
      price_cents: priced.lineUnitCents[idx],
      options: priced.resolvedOptions[idx],
      special_instructions: null,
    })),
  });
  const cancelAndFail = async (message: string, status: number, code?: string) => {
    try {
      await stripe.paymentIntents.cancel(paymentIntent.id);
    } catch (cancelErr) {
      console.error("[payments] gift_hold: could not cancel PaymentIntent", paymentIntent.id, cancelErr);
    }
    return jsonResponse({ error: message, ...(code ? { code } : {}) }, status);
  };
  if (cartErr) {
    console.error("[payments] gift_hold: failed to persist cart:", cartErr.message, "pi:", paymentIntent.id);
    return await cancelAndFail("Could not save the gift. Please try again.", 500);
  }

  const { error: holdErr } = await db.rpc("gift_offer_set_hold", {
    p_offer_id: offerId,
    p_stripe_pi_id: paymentIntent.id,
    p_subtotal: subtotalCents,
    p_tax: taxCents,
    p_total: totalCents,
  });
  if (holdErr) {
    console.error("[payments] gift_hold: gift_offer_set_hold failed:", holdErr.message, "pi:", paymentIntent.id);
    return await cancelAndFail("Could not save the gift. Please try again.", 500);
  }
  // set_hold only moves draft/awaiting_payment: confirm it took THIS PaymentIntent.
  const { data: after } = await db.from("gift_offers").select("status, stripe_pi_id").eq("id", offerId).maybeSingle();
  if (!after || after.stripe_pi_id !== paymentIntent.id || after.status !== "awaiting_payment") {
    return await cancelAndFail("gift_not_open", 409, "gift_not_open");
  }

  return jsonResponse({
    clientSecret: paymentIntent.client_secret,
    ephemeralKey: ephemeralKey.secret,
    customer: customerId,
    publishableKey,
    serverTotalCents: totalCents,
    paymentFailures: 0, // a new PaymentIntent: nothing refused yet
    serverBreakdown: { subtotalCents, taxCents, taxRate: tax.rate, taxSource: tax.source, tipCents: 0, discountCents: 0, totalCents },
  });
}

/** Actions that create something in Stripe: blocked while platform_flags.payments_enabled is false. */
const PAYMENT_ACTIONS = new Set(["ensure_customer", "create_payment_intent", "create_setup_intent", "gift_hold"]);

Deno.serve(async (req: Request): Promise<Response> => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS_HEADERS });
  if (req.method !== "POST") return errorResponse("Method not allowed", 405);

  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return errorResponse("Invalid JSON body"); }
  const action = typeof body.action === "string" ? body.action : null;

  // ── JWT verification (P0-3 / FIX #7) ──────────────────────────────────────
  // ALL three actions operate on the authenticated caller's own identity.
  // verifyCaller validates the token; authUserId is the only trusted user id.
  // body.user_id is never used for auth or DB lookups (was an IDOR on the
  // Stripe customer in ensure_customer / create_setup_intent before this fix).
  const auth = await verifyCaller(req);
  if (auth instanceof Response) return auth;
  const authUserId = auth.authUserId;

  // Lote H / A8: payments switch. Charge-side actions only (they create a Stripe customer, PaymentIntent or
  // SetupIntent); quote_order and the waiter actions never touch Stripe and stay available.
  if (action !== null && PAYMENT_ACTIONS.has(action)) {
    const off = await paymentsGate(() => getAdminClient() as unknown as FlagsReader, CORS_HEADERS);
    if (off) return off;
  }

  try {
    switch (action) {
      case "ensure_customer":       return await handleEnsureCustomer(authUserId);
      case "quote_order":           return await handleQuoteOrder(body, auth.userClient);
      case "create_payment_intent": return await handleCreatePaymentIntent(body, authUserId, auth.userClient);
      case "create_setup_intent":   return await handleCreateSetupIntent(authUserId);
      // Waiter takes an order at a table — no payment. Needs the caller-scoped
      // client so is_waiter_of_table() is evaluated as the caller.
      case "create_waiter_order":   return await handleCreateWaiterOrder(body, authUserId, auth.userClient);
      // Edit a dish while the kitchen hasn't started the ticket (D-63). Caller-scoped
      // client so the employee check is evaluated as the caller.
      case "update_waiter_order_item":
        return await handleUpdateWaiterOrderItem(body, authUserId, auth.userClient);
      // Waiter starts settling a tab. Caller-scoped client so tab_amount_due checks
      // the permission as the caller. The public card page (tab-pay EF) creates the PI.
      case "create_tab_payment":
        return await handleCreateTabPayment(body, authUserId, auth.userClient);
      // Gift between users: the sender's card is only HELD (manual capture); see handleGiftHold.
      case "gift_hold":
        return await handleGiftHold(body, authUserId, auth.userClient);
      default: return errorResponse(`Unknown action: ${action ?? "(none)"}`);
    }
  } catch (err) {
    console.error(`[payments] error in action "${action}":`, err);
    return errorResponse("Internal server error", 500);
  }
});
