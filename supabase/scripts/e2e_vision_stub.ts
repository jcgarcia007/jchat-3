// SOLO para test_306_e2e_local.mjs: corre la Edge Function REAL moderate-match-photo contestando en lugar de Google Vision (no sale nada a internet).
// El veredicto lo fija E2E_SAFESEARCH (JSON de safeSearchAnnotation).
const realFetch = globalThis.fetch;
globalThis.fetch = (input: string | URL | Request, init?: RequestInit) => {
  const url = typeof input === "string" ? input : input instanceof URL ? input.href : input.url;
  if (url.startsWith("https://vision.googleapis.com/")) {
    const annotation = JSON.parse(Deno.env.get("E2E_SAFESEARCH") ?? "{}");
    return Promise.resolve(new Response(JSON.stringify({ responses: [{ safeSearchAnnotation: annotation }] }), { status: 200 }));
  }
  return realFetch(input, init);
};
await import("../functions/moderate-match-photo/index.ts");
