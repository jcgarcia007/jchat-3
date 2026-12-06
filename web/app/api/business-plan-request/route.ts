/**
 * JChat 3.0 — POST /api/business-plan-request: the Custom-plan request form of /pricing/business sends here.
 *
 * Why a route handler and not a direct supabase.rpc from the browser: the browser cannot know its own IP, and the RPC's per-IP limit needs it.
 * Here we read the client IP, store only an HMAC of it (never the address), verify hCaptcha and call the RPC `submit_business_plan_request_server`
 * (migration 276) with the SERVER key (service_role): since 276 the browser/anon/authenticated roles can no longer execute the RPC (S-02). The
 * visitor's session is read here (getUser) and its id is passed as p_user_id. The RPC validates and rate-limits (3 per hour per email / ip_hash,
 * 30 per hour in total).
 *
 * The rules (closed by default in production, JSON only, own origins only) live in lib/businessPlanRequest.ts, where they are unit-tested.
 * NO e-mail is sent in this spec. TODO spec 4: the RPC will queue outbound_emails kind='business_plan_request' → SALES_EMAIL.
 */

import { handleBusinessPlanRequest } from "@/lib/businessPlanRequest";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import { supabaseAdmin, isSupabaseAdminConfigured } from "@/lib/supabaseAdmin";

export const dynamic = "force-dynamic";

export async function POST(req: Request) {
  return handleBusinessPlanRequest(req, {
    env: process.env,
    fetchImpl: fetch,
    adminConfigured: isSupabaseAdminConfigured,
    submit: async (args) => {
      const { data, error } = await supabaseAdmin.rpc("submit_business_plan_request_server", args);
      return { data, error: error ? { message: error.message } : null };
    },
    getUserId: async () => {
      // The visitor's own session (cookies), only to know WHO is asking: user_id stays null for a guest.
      const supabase = await createSupabaseServerClient();
      const { data: auth } = await supabase.auth.getUser();
      return auth.user?.id ?? null;
    },
    logError: (message) => console.error(message),
  });
}
