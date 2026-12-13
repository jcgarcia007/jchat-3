// Test helper (WEB-INV1): loads a lib/*.ts module whose relative imports have no extension (the Next/TypeScript style) under node:test.
// Transpiles the module and its relative imports with the project's own `typescript` into a temp folder and imports the result.
import { mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import ts from "typescript";

export async function loadTs(path) {
  const out = mkdtempSync(join(tmpdir(), "jchat-ts-"));
  const done = new Map();
  function emit(file) {
    if (done.has(file)) return done.get(file);
    const target = join(out, `${done.size}.mjs`);
    done.set(file, target);
    let code = ts.transpileModule(readFileSync(file, "utf8"), { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 } }).outputText;
    code = code.replace(/from ["'](\.[^"']+)["']/g, (_m, rel) => {
      const dep = resolve(dirname(file), rel.endsWith(".ts") ? rel : `${rel}.ts`);
      return `from "${pathToFileURL(emit(dep)).href}"`;
    });
    writeFileSync(target, code);
    return target;
  }
  return import(pathToFileURL(emit(resolve(path))).href);
}
