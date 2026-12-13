"use client";

/**
 * What Mesas and Salas share to draw the same QR: the venue, the remembered style/background/logo, the logos and the thumbnail.
 */

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { supabase, isSupabaseConfigured } from "@/lib/supabase";
import { DEFAULT_QR_OPTIONS, loadQrPrefs, qrSvg, saveQrPrefs, type QrOptions } from "@/lib/qrRender";
import { loadImageDataUrl } from "@/services/qr";

export const JCHAT_LOGO_SRC = "/brand/jchat-icon-192.png";

export interface QrVenue {
  id: string;
  name: string;
  slug: string | null;
  subdomain: string | null;
  logo_url: string | null;
}

export function useQrVenue(businessId: string | null | undefined): QrVenue | null {
  const [venue, setVenue] = useState<QrVenue | null>(null);
  useEffect(() => {
    if (!businessId || !isSupabaseConfigured) return;
    let active = true;
    void supabase
      .from("businesses")
      .select("id, name, slug, subdomain, logo_url")
      .eq("id", businessId)
      .maybeSingle()
      .then(({ data }) => {
        if (active && data) setVenue(data as QrVenue);
      });
    return () => {
      active = false;
    };
  }, [businessId]);
  return venue?.id === businessId ? venue : null;
}

function browserStorage(): Storage | null {
  try {
    return window.localStorage;
  } catch {
    return null;
  }
}

/** Style, background and logo, remembered per venue in this browser. */
export function useQrPrefs(businessId: string | null | undefined): [QrOptions, (next: QrOptions) => void] {
  // The venue is only known in the browser (after its request), so reading storage here cannot differ from a server render.
  const stored = useMemo(() => (businessId ? loadQrPrefs(browserStorage(), businessId) : DEFAULT_QR_OPTIONS), [businessId]);
  const [picked, setPicked] = useState<{ id: string; opts: QrOptions } | null>(null);
  const set = useCallback(
    (next: QrOptions) => {
      if (!businessId) return;
      setPicked({ id: businessId, opts: next });
      saveQrPrefs(browserStorage(), businessId, next);
    },
    [businessId],
  );
  return [picked && picked.id === businessId ? picked.opts : stored, set];
}

export interface QrLogos {
  jchat: string | null;
  venue: string | null;
  /** The venue has an image but it could not be read: it is drawn without logo. */
  venueFailed: boolean;
  ready: boolean;
}

export function useQrLogos(venueLogoUrl: string | null | undefined): QrLogos {
  const [logos, setLogos] = useState<QrLogos>({ jchat: null, venue: null, venueFailed: false, ready: false });
  useEffect(() => {
    let active = true;
    void (async () => {
      const [jchat, venue] = await Promise.all([
        loadImageDataUrl(JCHAT_LOGO_SRC),
        venueLogoUrl ? loadImageDataUrl(venueLogoUrl) : Promise.resolve(null),
      ]);
      if (active) setLogos({ jchat, venue, venueFailed: !!venueLogoUrl && !venue, ready: true });
    })();
    return () => {
      active = false;
    };
  }, [venueLogoUrl]);
  return logos;
}

/** The logo the chosen options actually draw. */
export function chosenLogo(opts: QrOptions, logos: QrLogos): string | null {
  return opts.logo === "jchat" ? logos.jchat : opts.logo === "venue" ? logos.venue : null;
}

/** QR preview as an <img>. Always on white, so a transparent choice is still legible in the dark panel. */
export function QrImage({ url, opts, logo, size, alt }: { url: string; opts: QrOptions; logo: string | null; size: number; alt: string }) {
  const src = useMemo(() => `data:image/svg+xml;charset=utf-8,${encodeURIComponent(qrSvg(url, opts, logo))}`, [url, opts, logo]);
  // eslint-disable-next-line @next/next/no-img-element
  return <img src={src} alt={alt} width={size} height={size} data-qr-url={url} style={{ display: "block", background: "#ffffff", borderRadius: "6px", maxWidth: "100%", height: "auto" }} />;
}

/** Thumbnail drawn only when it gets near the screen (a venue can have many tables). */
export function QrThumb({ url, opts, logo, size = 64, alt }: { url: string; opts: QrOptions; logo: string | null; size?: number; alt: string }) {
  const ref = useRef<HTMLSpanElement>(null);
  const [visible, setVisible] = useState(() => typeof IntersectionObserver === "undefined");
  useEffect(() => {
    const el = ref.current;
    if (!el || visible) return;
    const io = new IntersectionObserver(
      (entries) => {
        if (entries.some((e) => e.isIntersecting)) setVisible(true);
      },
      { rootMargin: "200px" },
    );
    io.observe(el);
    return () => io.disconnect();
  }, [visible]);
  return (
    <span ref={ref} style={{ display: "inline-block", width: size, height: size, flexShrink: 0, borderRadius: "6px", background: "#ffffff" }}>
      {visible && <QrImage url={url} opts={opts} logo={logo} size={size} alt={alt} />}
    </span>
  );
}
