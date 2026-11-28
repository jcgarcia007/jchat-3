import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { classifyDmMediaUrl } from "./dmMedia.ts";

const C = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const U = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";

Deno.test("a dm-media path {conversation}/{uid}/{file} is looked at", () => {
  for (const p of [`${C}/${U}/1790000000000_ab12cd.jpg`, `${C}/${U}/1790000000000_ab12cd.png`]) {
    assertEquals(classifyDmMediaUrl(p), { kind: "bucket", path: p });
  }
});

Deno.test("external or foreign values are never looked at as bucket objects (so never 'clear')", () => {
  for (const v of [
    "https://evil.example/x.jpg",
    "http://169.254.169.254/latest",
    "file:///var/mobile/x.jpg",
    "content://media/1",
    "data:image/png;base64,AAAA",
    "javascript:alert(1)",
    "//evil.example/x.jpg",
    `https://klfsgcfoahdtkojyqspd.supabase.co/storage/v1/object/public/post-media/${U}/x.jpg`,
    `${C}/${U}/../../other/x.jpg`,
    `${C}/${U}/..x.jpg`,
    `/${C}/${U}/x.jpg`,
    `${C}/x.jpg`,
    `${C}/${U}/sub/x.jpg`,
    "random.jpg",
    "../etc/passwd",
    "",
    `${C}/${U}/${"a".repeat(600)}.jpg`,
  ]) assertEquals(classifyDmMediaUrl(v).kind, "reject", v.slice(0, 60));
  for (const v of [null, undefined, 3, {}]) assertEquals(classifyDmMediaUrl(v).kind, "reject");
});
