"use client";

/**
 * JChat 3.0 — Custom-plan request form (modal) of /pricing/business. Replaces the temporary mailto of phase C.
 *
 * A <div role="dialog" aria-modal="true"> with its own backdrop, focus trap and Esc (WEB-C1, 2026-12-08). It is deliberately NOT a native modal
 * dialog element: opening it as modal puts it in the browser top layer, which nothing can cover, and the hCaptcha challenge (a child of <body>, z-index 2147483647)
 * ended up hidden BEHIND the form, so the request was never sent. The overlay's z-index (1000) is far below the challenge's. Fields: business name, number of venues, phone (optional),
 * e-mail (prefilled from the session) and message (optional). It runs the invisible hCaptcha, then POSTs to /api/business-plan-request, which
 * rate-limits (3 per hour) and stores the request through the RPC of migration 269. Success: "Thanks, we will write to you in 1 business day at {email}".
 *
 * NO e-mail is sent in this spec. TODO spec 4: the RPC will queue outbound_emails kind='business_plan_request' → SALES_EMAIL (ventas@jchat.cloud);
 * until then Juan reads the requests with the read-only query documented in supabase/migrations/269_business_plan_requests.sql.
 */

import { useCallback, useEffect, useRef, useState } from "react";
import { useLocale, useTranslations } from "next-intl";
import { IconAlertCircle, IconCheck, IconLoader2, IconX } from "@tabler/icons-react";
import InvisibleCaptcha, { type InvisibleCaptchaHandle } from "@/components/InvisibleCaptcha";
import { supabase, isSupabaseConfigured } from "@/lib/supabase";
import { CAPTCHA_TIMEOUT_MS, getTokenWithTimeout, nextTabTarget } from "@/lib/captchaToken";

type Status = "idle" | "sending" | "done";

const TABBABLE = 'a[href], button:not([disabled]), input:not([disabled]), textarea:not([disabled]), select:not([disabled]), [tabindex]:not([tabindex="-1"])';

const FIELD: React.CSSProperties = {
  width: "100%", minHeight: 44, padding: "0 12px", borderRadius: 8, fontSize: 15, boxSizing: "border-box",
  border: "1px solid rgb(var(--ink-rgb) / .25)", background: "rgb(var(--white-rgb))", color: "var(--land-text)", fontFamily: "inherit",
};
const LABEL: React.CSSProperties = { display: "grid", gap: 6, fontSize: 14, fontWeight: 600, color: "var(--land-text)" };

export default function CustomPlanForm({ open, onClose }: { open: boolean; onClose: () => void }) {
  const t = useTranslations("pricingBusiness");
  const locale = useLocale();
  const panelRef = useRef<HTMLDivElement>(null);
  const openerRef = useRef<HTMLElement | null>(null);
  const openRef = useRef(open);
  // True while hCaptcha shows its visible challenge: our focus trap and Esc/backdrop close step aside so the challenge gets the focus.
  const [challengeOpen, setChallengeOpen] = useState(false);
  const challengeOpenRef = useRef(false);
  const captchaRef = useRef<InvisibleCaptchaHandle>(null);

  const [status, setStatus] = useState<Status>("idle");
  const [error, setError] = useState<string | null>(null);
  const [name, setName] = useState("");
  const [locations, setLocations] = useState("1");
  const [phone, setPhone] = useState("");
  const [email, setEmail] = useState("");
  const [message, setMessage] = useState("");
  const [sentTo, setSentTo] = useState("");

  // On open: remember who had the focus, lock the page scroll, focus the first field and prefill the e-mail from the session when there is one.
  useEffect(() => {
    openRef.current = open;
    if (!open) return;
    openerRef.current = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    const previousOverflow = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    const raf = requestAnimationFrame(() => (panelRef.current?.querySelector<HTMLElement>("input") ?? panelRef.current?.querySelector<HTMLElement>("button"))?.focus());
    if (isSupabaseConfigured) {
      void supabase.auth
        .getUser()
        .then(({ data }) => {
          const known = data.user?.email;
          if (known) setEmail((current) => current || known);
        })
        .catch(() => {
          // Offline or blocked: the visitor just types the address.
        });
    }
    return () => {
      cancelAnimationFrame(raf);
      document.body.style.overflow = previousOverflow;
      openerRef.current?.focus?.();
    };
  }, [open]);

  const onChallengeOpen = useCallback(() => {
    challengeOpenRef.current = true;
    setChallengeOpen(true);
  }, []);
  const onChallengeClose = useCallback(() => {
    challengeOpenRef.current = false;
    setChallengeOpen(false);
  }, []);

  // Esc closes and Tab stays inside the form, except while the hCaptcha challenge is on screen (it lives outside this panel and needs the focus).
  useEffect(() => {
    if (!open) return;
    function onKeyDown(e: KeyboardEvent) {
      if (challengeOpenRef.current) return;
      if (e.key === "Escape") {
        e.preventDefault();
        close();
        return;
      }
      if (e.key !== "Tab" || !panelRef.current) return;
      const focusables = Array.from(panelRef.current.querySelectorAll<HTMLElement>(TABBABLE)).filter((el) => el.offsetParent !== null);
      const target = nextTabTarget(focusables, document.activeElement as HTMLElement | null, e.shiftKey);
      if (target) {
        e.preventDefault();
        target.focus();
      }
    }
    document.addEventListener("keydown", onKeyDown);
    return () => document.removeEventListener("keydown", onKeyDown);
    // No deps on purpose: close() reads the current status/handlers, and re-binding on every render is cheap.
  });

  function close() {
    // After a successful send the next opening starts from an empty form.
    if (status === "done") {
      setStatus("idle");
      setName("");
      setLocations("1");
      setPhone("");
      setMessage("");
    }
    setError(null);
    // Closing while a captcha answer is pending cancels it (otherwise the invisible widget would keep its challenge open).
    if (status === "sending") captchaRef.current?.reset();
    onChallengeClose(); // hCaptcha's onClose is not guaranteed on reset/solve: never leave the trap and Esc disabled
    onClose();
  }

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    if (status === "sending") return;
    setError(null);
    setStatus("sending");

    // hCaptcha (same as guest-tab): a failed challenge aborts, a disabled one (no sitekey) goes on.
    // getToken() can stay pending for ever (challenge hidden, iframe blocked): after CAPTCHA_TIMEOUT_MS it counts as failed and is cancelled.
    const captcha = captchaRef.current
      ? await getTokenWithTimeout(() => captchaRef.current!.getToken(), () => captchaRef.current?.reset(), CAPTCHA_TIMEOUT_MS, onChallengeClose)
      : { status: "disabled" as const };
    if (captcha.status === "failed") {
      setStatus("idle");
      // The visitor closed the form meanwhile: back to idle silently, the error would greet them on the next opening.
      if (openRef.current) setError(t("form.errorCaptcha"));
      return;
    }

    try {
      const res = await fetch("/api/business-plan-request", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({
          business_name: name,
          locations_count: Number(locations),
          phone,
          email,
          message,
          locale,
          captcha_token: captcha.status === "ok" ? captcha.token : undefined,
        }),
      });
      const body = (await res.json().catch(() => null)) as { ok?: boolean; code?: string } | null;
      if (res.ok && body?.ok === true) {
        setSentTo(email.trim());
        setStatus("done");
        return;
      }
      setStatus("idle");
      if (body?.code === "RATE_LIMIT") setError(t("form.errorRateLimit"));
      else if (body?.code === "INVALID") setError(t("form.errorInvalid"));
      else if (body?.code === "CAPTCHA") setError(t("form.errorCaptcha"));
      else setError(t("form.errorGeneric"));
    } catch {
      setStatus("idle");
      setError(t("form.errorGeneric"));
    }
  }

  return (
    <div
      hidden={!open}
      onMouseDown={(e) => {
        // A click on the backdrop (the overlay itself, outside the panel) closes it, unless the hCaptcha challenge is open.
        if (e.target === e.currentTarget && !challengeOpenRef.current) close();
      }}
      className="pb-overlay"
    >
      <style>{`
        .pb-overlay { position: fixed; inset: 0; z-index: 1000; display: flex; align-items: center; justify-content: center; padding: 16px; background: rgb(var(--ink-rgb) / .5); color: var(--land-text); }
        .pb-overlay[hidden] { display: none; }
        .pb-panel { width: 520px; max-width: calc(100vw - 24px); }
        .pb-panel input:focus-visible, .pb-panel textarea:focus-visible, .pb-panel button:focus-visible { outline: 3px solid var(--land-text); outline-offset: 2px; }
      `}</style>
      <div ref={panelRef} role="dialog" aria-modal={challengeOpen ? "false" : "true"} aria-labelledby="pb-form-title" className="pb-panel" data-challenge-open={challengeOpen ? "true" : undefined}>
      <div style={{ background: "rgb(var(--white-rgb))", borderRadius: 18, padding: 24, boxShadow: "var(--land-shadow)", maxHeight: "calc(100vh - 32px)", overflowY: "auto" }}>
        <div style={{ display: "flex", alignItems: "flex-start", justifyContent: "space-between", gap: 12, marginBottom: 12 }}>
          <h2 id="pb-form-title" style={{ fontFamily: "var(--font-grotesk), system-ui, sans-serif", fontSize: 24, fontWeight: 700, letterSpacing: "-.03em", margin: 0 }}>
            {t("form.title")}
          </h2>
          <button type="button" onClick={close} aria-label={t("form.close")} style={{ minWidth: 44, minHeight: 44, border: "none", background: "transparent", cursor: "pointer", color: "var(--land-text)", display: "inline-flex", alignItems: "center", justifyContent: "center" }}>
            <IconX size={20} aria-hidden />
          </button>
        </div>

        {status === "done" ? (
          <div>
            <p role="status" style={{ display: "flex", alignItems: "flex-start", gap: 10, fontSize: 15, lineHeight: 1.55, margin: "0 0 20px" }}>
              <IconCheck size={20} aria-hidden style={{ color: "var(--pb-teal)", flexShrink: 0, marginTop: 2 }} />
              <span>{t("form.success", { email: sentTo })}</span>
            </p>
            <button type="button" onClick={close} style={{ minHeight: 48, width: "100%", borderRadius: 10, border: "none", background: "var(--land-text)", color: "var(--on-brand)", fontSize: 15, fontWeight: 700, cursor: "pointer" }}>
              {t("form.close")}
            </button>
          </div>
        ) : (
          <form onSubmit={submit} style={{ display: "grid", gap: 14 }}>
            <p style={{ fontSize: 14, lineHeight: 1.55, color: "var(--land-sub)", margin: 0 }}>{t("form.intro")}</p>

            <label style={LABEL}>
              {t("form.nameLabel")}
              <input value={name} onChange={(e) => setName(e.target.value)} required maxLength={120} autoComplete="organization" style={FIELD} />
            </label>

            <label style={LABEL}>
              {t("form.locationsLabel")}
              <input type="number" inputMode="numeric" min={1} max={999} step={1} value={locations} onChange={(e) => setLocations(e.target.value)} required style={FIELD} />
            </label>

            <label style={LABEL}>
              <span>{t("form.phoneLabel")} <span style={{ fontWeight: 400, color: "var(--land-sub)" }}>{t("form.optional")}</span></span>
              <input type="tel" value={phone} onChange={(e) => setPhone(e.target.value)} maxLength={40} autoComplete="tel" style={FIELD} />
            </label>

            <label style={LABEL}>
              {t("form.emailLabel")}
              <input type="email" value={email} onChange={(e) => setEmail(e.target.value)} required maxLength={200} autoComplete="email" style={FIELD} />
            </label>

            <label style={LABEL}>
              <span>{t("form.messageLabel")} <span style={{ fontWeight: 400, color: "var(--land-sub)" }}>{t("form.optional")}</span></span>
              <textarea value={message} onChange={(e) => setMessage(e.target.value)} maxLength={2000} rows={4} style={{ ...FIELD, minHeight: 96, padding: 12, resize: "vertical" }} />
            </label>

            <InvisibleCaptcha ref={captchaRef} onChallengeOpen={onChallengeOpen} onChallengeClose={onChallengeClose} />

            {error && (
              <div role="alert" style={{ display: "flex", alignItems: "flex-start", gap: 8, padding: "10px 14px", borderRadius: 8, background: "color-mix(in srgb, var(--color-danger) 10%, transparent)", border: "1px solid color-mix(in srgb, var(--color-danger) 25%, transparent)", fontSize: 14 }}>
                <IconAlertCircle size={16} aria-hidden style={{ color: "var(--color-danger)", flexShrink: 0, marginTop: 2 }} />
                <span>{error}</span>
              </div>
            )}

            <div style={{ display: "flex", gap: 10, flexWrap: "wrap" }}>
              <button
                type="submit"
                disabled={status === "sending"}
                style={{ flex: "1 1 200px", minHeight: 48, borderRadius: 10, border: "none", background: "var(--land-peach)", color: "var(--on-brand)", fontSize: 15, fontWeight: 700, cursor: status === "sending" ? "wait" : "pointer", display: "inline-flex", alignItems: "center", justifyContent: "center", gap: 8 }}
              >
                {status === "sending" ? (
                  <>
                    <IconLoader2 size={16} aria-hidden style={{ animation: "pb-spin 1s linear infinite" }} />
                    {t("form.sending")}
                  </>
                ) : (
                  t("form.submit")
                )}
              </button>
              <button type="button" onClick={close} style={{ flex: "0 1 120px", minHeight: 48, borderRadius: 10, border: "2px solid var(--land-text)", background: "transparent", color: "var(--land-text)", fontSize: 15, fontWeight: 700, cursor: "pointer" }}>
                {t("form.cancel")}
              </button>
            </div>
          </form>
        )}
      </div>
      </div>
    </div>
  );
}
