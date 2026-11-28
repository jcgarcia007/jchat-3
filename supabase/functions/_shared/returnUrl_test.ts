import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { isAllowedReturnUrl, safeReturnUrl } from "./returnUrl.ts";

const DEF = "https://jchat.cloud/dashboard/billing";

Deno.test("accepts jchat.cloud over https and local dev", () => {
  for (const u of [
    "https://jchat.cloud/dashboard/billing?checkout=success",
    "https://jchat.cloud",
    "http://localhost:3000/dashboard/billing",
    "http://127.0.0.1:3000/x",
    "http://localhost/x",
  ]) assertEquals(isAllowedReturnUrl(u), true, u);
});

Deno.test("rejects every other origin", () => {
  for (const u of [
    "https://evil.com/",
    "https://jchat.cloud.evil.com/",
    "https://evil.com/https://jchat.cloud",
    "https://jchat.cloud@evil.com/",
    "https://user:pw@jchat.cloud/",
    "https://www.jchat.cloud/",
    "https://sub.jchat.cloud/",
    "http://jchat.cloud/",
    "https://jchat.cloud:8443/",
    "https://localhost/",
    "http://localhost.evil.com/",
    "http://evil.com/localhost",
    "javascript:alert(1)",
    "data:text/html,x",
    "//evil.com",
    "/relative/path",
    "https://jchat.cloud\\@evil.com",
    "https://jchat.cloud/\nx",
    "",
    "not a url",
  ]) assertEquals(isAllowedReturnUrl(u), false, JSON.stringify(u));
  for (const v of [undefined, null, 5, {}, ["https://jchat.cloud"]]) assertEquals(isAllowedReturnUrl(v), false);
});

Deno.test("safeReturnUrl falls back to the default", () => {
  assertEquals(safeReturnUrl("https://evil.com/", DEF), DEF);
  assertEquals(safeReturnUrl(undefined, DEF), DEF);
  assertEquals(safeReturnUrl("https://jchat.cloud/dashboard/billing?x=1", DEF), "https://jchat.cloud/dashboard/billing?x=1");
});
