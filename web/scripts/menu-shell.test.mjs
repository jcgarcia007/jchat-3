// Guards for the public menu's scrolling. The real check (in a browser) is
// menu-scroll.e2e.mjs; these keep the two causes from coming back unnoticed.
//   node --test scripts/menu-shell.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";

const base = new URL("../app/m/[slug]/", import.meta.url);
const read = (path) => readFileSync(new URL(path, base), "utf8");

/** The style object of the first JSX element whose opening matches `opening`. */
function styleAfter(source, opening) {
  const start = source.search(opening);
  assert.ok(start >= 0, `element ${opening} not found`);
  const style = source.indexOf("style={{", start);
  return source.slice(style, source.indexOf("}}", style));
}

test("the element that anchors the floats (transform) is not the one that scrolls", () => {
  const source = read("MenuPageClient.tsx");
  const shell = styleAfter(source, /<main\s+data-theme/);
  assert.match(shell, /transform:/);
  assert.doesNotMatch(shell, /overflow(Y)?:\s*"(auto|scroll)"/);
  const scroller = styleAfter(source, /<div\s+data-menu-scroller/);
  assert.match(scroller, /overflowY:\s*"auto"/);
  assert.doesNotMatch(scroller, /transform:|filter:|contain:/);
});

test("no template uses scrollIntoView: it moves the menu, not only its own strip", () => {
  const files = readdirSync(new URL("templates/", base), { recursive: true }).filter((f) => f.endsWith(".tsx") || f.endsWith(".ts"));
  assert.ok(files.length > 40);
  const offenders = files.filter((f) => /\.scrollIntoView\(/.test(read(`templates/${f}`)));
  assert.deepEqual(offenders, []);
});

test("centerChip only scrolls the strip, horizontally", () => {
  const source = read("templates/shared/centerChip.ts");
  assert.match(source, /strip\.scrollTo\(\{ left:/);
  assert.doesNotMatch(source, /top:/);
});
