#!/usr/bin/env node
/**
 * JChat 3.0 — E6e / migration 304: prueba LOCAL de punta a punta de "los archivos de DM de la otra persona al eliminar una cuenta".
 *
 *   node supabase/scripts/test_304_e2e_local.mjs            # corre los escenarios y dice qué pasa (exit 1 si algo no cumple lo esperado)
 *
 * Qué hace de verdad (nada simulado): crea personas en el Auth LOCAL, sube archivos al Storage LOCAL con la sesión de cada una (con sus políticas),
 * inserta los mensajes, arranca la Edge Function `delete-account` REAL (deno, el mismo index.ts que se despliega) y la llama con la sesión de A
 * exactamente como la app; después arranca `chat-media-purge` REAL y le pasa las filas de la cola, como haría el cron (chat_media_purge_retry,
 * que aquí NO se llama: tiene la URL de producción escrita a mano y la bóveda local está vacía a propósito).
 *
 * SEGURIDAD: solo toca el contenedor local `supabase_db_jchat-local` y http://127.0.0.1:54321. Las claves locales se firman con el secreto JWT
 * del contenedor de Auth local; no se imprimen. Al terminar borra lo que creó (personas, archivos, reportes, cola) y dice lo que queda.
 *
 * Escenarios (cada uno con personas y conversación nuevas):
 *   S1  DM permanente A–B: A y B se envían foto y nota de voz; A elimina la cuenta.
 *   S2  chat de Match efímero A–C (dm_conversations.ephemeral_business_id): foto de cada una; A elimina la cuenta.
 *   S3  A–D con reportes en hold: A reportó una foto de D (archivo de D retenido); D reportó una foto de A (archivo de A retenido); cada una
 *       tiene además una foto sin reporte; A elimina la cuenta.
 */
import { execFileSync, spawn } from 'node:child_process';
import crypto from 'node:crypto';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const DB = 'supabase_db_jchat-local';
const AUTH = 'supabase_auth_jchat-local';
const API = 'http://127.0.0.1:54321';
const DOCKER = '/Applications/Docker.app/Contents/Resources/bin/docker';
const DEL_PORT = 8391;
const PURGE_PORT = 8392;
if (!DB.includes('local')) throw new Error('REFUSING: not a local container');

const env = { ...process.env, PATH: `/Applications/Docker.app/Contents/Resources/bin:${process.env.PATH}`, DOCKER_HOST: `unix://${process.env.HOME}/.docker/run/docker.sock` };

function sql(q) {
  return execFileSync(DOCKER, ['exec', '-i', DB, 'psql', '-U', 'postgres', '-d', 'postgres', '-At', '-F', '|', '-v', 'ON_ERROR_STOP=1', '-c', q], { env, encoding: 'utf8' }).trim();
}
// Triggers off (push / moderation dispatch use pg_net + vault; the vault is empty locally, but nothing should even try) for fixture rows only.
function sqlFixture(q) {
  return sql(`set session_replication_role = replica; ${q}`);
}

const secret = execFileSync(DOCKER, ['exec', AUTH, 'printenv', 'GOTRUE_JWT_SECRET'], { env, encoding: 'utf8' }).trim();
const b64 = (b) => Buffer.from(b).toString('base64url');
function signKey(role) {
  const h = b64(JSON.stringify({ alg: 'HS256', typ: 'JWT' }));
  const p = b64(JSON.stringify({ iss: 'supabase-demo', role, exp: Math.floor(Date.now() / 1000) + 86400 }));
  return `${h}.${p}.${crypto.createHmac('sha256', secret).update(`${h}.${p}`).digest('base64url')}`;
}
const ANON = signKey('anon');
const SERVICE = signKey('service_role');
const PUSH_SECRET = crypto.randomBytes(16).toString('hex');
const RUN = crypto.randomBytes(3).toString('hex');

const created = { users: [], convs: [], reports: [], evidence: [] };
const results = [];
const notes = [];
function check(scenario, name, ok, detail = '') {
  results.push({ scenario, name, ok: !!ok, detail });
}

async function api(method, p, { token = SERVICE, apikey = ANON, body, headers = {} } = {}) {
  const res = await fetch(`${API}${p}`, { method, headers: { apikey, Authorization: `Bearer ${token}`, ...headers }, body });
  const text = await res.text();
  let json = null;
  try { json = text ? JSON.parse(text) : null; } catch { json = text; }
  return { status: res.status, body: json };
}

async function newPerson(tag) {
  const email = `e304-${RUN}-${tag}@e6e.invalid`;
  const password = crypto.randomBytes(12).toString('hex') + 'Aa1!';
  const r = await api('POST', '/auth/v1/admin/users', { body: JSON.stringify({ email, password, email_confirm: true }), headers: { 'Content-Type': 'application/json' } });
  if (r.status >= 300) throw new Error(`create user ${tag}: ${r.status}`);
  const id = r.body.id;
  created.users.push(id);
  const s = await api('POST', '/auth/v1/token?grant_type=password', { token: ANON, body: JSON.stringify({ email, password }), headers: { 'Content-Type': 'application/json' } });
  if (s.status !== 200) throw new Error(`sign in ${tag}: ${s.status}`);
  sql(`update public.users set username = 'e304${RUN}${tag}' where id = '${id}'`);
  return { id, token: s.body.access_token, tag };
}

async function upload(person, conv, name, kind) {
  const p = `${conv}/${person.id}/${name}`;
  const ct = kind === 'voice' ? 'audio/mp4' : 'image/jpeg';
  const r = await api('POST', `/storage/v1/object/dm-media/${p}`, { token: person.token, body: Buffer.from(`e304 ${RUN} ${name}`), headers: { 'Content-Type': ct } });
  if (r.status >= 300) throw new Error(`upload ${p}: ${r.status} ${JSON.stringify(r.body)}`);
  return p;
}

function newConversation(a, b, ephemeralBusiness = null) {
  const id = crypto.randomUUID();
  created.convs.push(id);
  const eb = ephemeralBusiness ? `'${ephemeralBusiness}'` : 'null';
  sqlFixture(`insert into public.dm_conversations (id, user_a, user_b, ephemeral_business_id) values ('${id}', '${a.id}', '${b.id}', ${eb})`);
  return id;
}

function addMessage(conv, sender, { media = null, voice = null, body = null }) {
  const id = crypto.randomUUID();
  const q = (v) => (v === null ? 'null' : `'${v}'`);
  sqlFixture(`insert into public.dm_messages (id, conversation_id, sender_id, body, media_url, voice_url, voice_duration_s) values ('${id}', '${conv}', '${sender.id}', ${q(body)}, ${q(media)}, ${q(voice)}, ${voice ? 5 : 'null'})`);
  return id;
}

const objectsOf = (conv) => sql(`select name from storage.objects where bucket_id = 'dm-media' and name like '${conv}/%' order by name`).split('\n').filter(Boolean);
const queueOf = (conv) => sql(`select bucket || ':' || path from public.chat_media_purge_queue where path like '${conv}/%' order by path`).split('\n').filter(Boolean);
const count = (q) => Number(sql(q));

async function report(person, messageId) {
  const r = await api('POST', '/rest/v1/rpc/report_content', { token: person.token, body: JSON.stringify({ p_content_type: 'dm_message', p_content_id: messageId, p_reason: 'harassment', p_details: null }), headers: { 'Content-Type': 'application/json' } });
  if (r.status !== 200) throw new Error(`report_content: ${r.status} ${JSON.stringify(r.body)}`);
  created.reports.push(r.body);
  return r.body;
}

async function deleteAccount(person) {
  const r = await fetch(`http://127.0.0.1:${DEL_PORT}/`, { method: 'POST', headers: { Authorization: `Bearer ${person.token}`, 'Content-Type': 'application/json' }, body: '{}' });
  const text = await r.text();
  return { status: r.status, text };
}

async function runPurge(convs) {
  const ids = sql(`select id from public.chat_media_purge_queue where ${convs.map((c) => `path like '${c}/%'`).join(' or ')}`).split('\n').filter(Boolean);
  if (ids.length === 0) return { ids: 0, answer: null };
  const r = await fetch(`http://127.0.0.1:${PURGE_PORT}/`, { method: 'POST', headers: { 'x-push-secret': PUSH_SECRET, 'Content-Type': 'application/json' }, body: JSON.stringify({ ids }) });
  return { ids: ids.length, answer: await r.text() };
}

// ───────────────────────────── servers ─────────────────────────────
const children = [];
function serve(file, port, extra = {}) {
  const child = spawn('deno', ['run', '-A', '--no-check', path.join(ROOT, file)], {
    cwd: ROOT,
    env: { ...env, DENO_SERVE_ADDRESS: `tcp:127.0.0.1:${port}`, SUPABASE_URL: API, SB_PUBLISHABLE_KEY: ANON, SB_SECRET_KEY: SERVICE, ...extra },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  let log = '';
  child.stdout.on('data', (d) => { log += d; });
  child.stderr.on('data', (d) => { log += d; });
  children.push(child);
  return { child, log: () => log };
}
async function waitUp(port, server) {
  for (let i = 0; i < 120; i++) {
    try { await fetch(`http://127.0.0.1:${port}/`, { method: 'OPTIONS' }); return; } catch { /* not yet */ }
    if (server.child.exitCode !== null) throw new Error(`deno exited: ${server.log().slice(-500)}`);
    await new Promise((r) => setTimeout(r, 500));
  }
  throw new Error(`function on ${port} did not start: ${server.log().slice(-500)}`);
}

// ───────────────────────────── scenarios ─────────────────────────────
async function s1() {
  const S = 'S1 DM A–B';
  const A = await newPerson('a1'); const B = await newPerson('b1');
  const conv = newConversation(A, B);
  const a = [await upload(A, conv, 'a-photo.jpg', 'photo'), await upload(A, conv, 'a-voice.m4a', 'voice')];
  const b = [await upload(B, conv, 'b-photo.jpg', 'photo'), await upload(B, conv, 'b-voice.m4a', 'voice')];
  addMessage(conv, A, { media: a[0] }); addMessage(conv, A, { voice: a[1] });
  addMessage(conv, B, { media: b[0] }); addMessage(conv, B, { voice: b[1] });
  check(S, 'antes: 4 objetos en dm-media (2 de A, 2 de B)', objectsOf(conv).length === 4, `${objectsOf(conv).length}`);
  const d = await deleteAccount(A);
  check(S, 'delete-account responde 200', d.status === 200, `${d.status} ${d.text.slice(0, 80)}`);
  check(S, 'la conversación y sus 4 mensajes caen en cascada', count(`select count(*) from public.dm_conversations where id = '${conv}'`) === 0 && count(`select count(*) from public.dm_messages where conversation_id = '${conv}'`) === 0);
  const mineLeft = objectsOf(conv).filter((n) => n.includes(`/${A.id}/`));
  check(S, 'los archivos de A (quien elimina) se borran: 0 quedan', mineLeft.length === 0, `quedan ${mineLeft.length}`);
  const queued = queueOf(conv);
  notes.push(`${S}: tras eliminar a A, en dm-media quedan ${objectsOf(conv).length} objeto(s) de la conversación; en la cola hay ${queued.length}`);
  check(S, 'los archivos de B se encolan para borrarse (2 filas en chat_media_purge_queue)', queued.length === 2, `cola: ${queued.length}`);
  const p = await runPurge([conv]);
  notes.push(`${S}: chat-media-purge → ${p.answer}`);
  const left = objectsOf(conv);
  check(S, 'después de la purga no queda ningún objeto de la conversación (ni de B)', left.length === 0, `quedan ${left.length}: ${left.join(', ')}`);
}

async function s2() {
  const S = 'S2 Match efímero A–C';
  const biz = sql('select id from public.businesses order by created_at limit 1');
  const A = await newPerson('a2'); const C = await newPerson('c2');
  const conv = newConversation(A, C, biz);
  const a = await upload(A, conv, 'a-photo.jpg', 'photo');
  const c = await upload(C, conv, 'c-photo.jpg', 'photo');
  addMessage(conv, A, { media: a }); addMessage(conv, C, { media: c });
  check(S, 'la conversación es efímera (ephemeral_business_id)', count(`select count(*) from public.dm_conversations where id = '${conv}' and ephemeral_business_id is not null`) === 1);
  const d = await deleteAccount(A);
  check(S, 'delete-account responde 200', d.status === 200, `${d.status}`);
  check(S, 'los archivos de A se borran', objectsOf(conv).filter((n) => n.includes(`/${A.id}/`)).length === 0);
  notes.push(`${S}: tras eliminar a A quedan ${objectsOf(conv).length} objeto(s); cola ${queueOf(conv).length}`);
  await runPurge([conv]);
  check(S, 'después de la purga no queda nada de C en dm-media', objectsOf(conv).length === 0, `quedan ${objectsOf(conv).length}`);
}

async function s3() {
  const S = 'S3 reportes en hold A–D';
  const A = await newPerson('a3'); const D = await newPerson('d3');
  const conv = newConversation(A, D);
  const aHeld = await upload(A, conv, 'a-held.jpg', 'photo');
  const aFree = await upload(A, conv, 'a-free.jpg', 'photo');
  const dHeld = await upload(D, conv, 'd-held.jpg', 'photo');
  const dFree = await upload(D, conv, 'd-free.jpg', 'photo');
  const mAHeld = addMessage(conv, A, { media: aHeld, body: 'foto de A reportada' });
  addMessage(conv, A, { media: aFree });
  const mDHeld = addMessage(conv, D, { media: dHeld, body: 'foto de D reportada' });
  addMessage(conv, D, { media: dFree });
  const rByA = await report(A, mDHeld); // A reportó a D: el archivo de D queda en hold
  const rByD = await report(D, mAHeld); // D reportó a A: el archivo de A queda en hold (delete-account lo copia a report-evidence)
  const d = await deleteAccount(A);
  check(S, 'delete-account responde 200', d.status === 200, `${d.status} ${d.text.slice(0, 80)}`);
  check(S, 'los mensajes (también los reportados) caen en cascada con la conversación', count(`select count(*) from public.dm_messages where conversation_id = '${conv}'`) === 0);
  check(S, 'los dos reportes sobreviven con su snapshot (cuerpo y ruta del archivo)', count(`select count(*) from public.reports where id in ('${rByA}', '${rByD}') and snapshot->>'media_url' is not null and snapshot->>'body' is not null`) === 2);
  const ev = sql(`select jsonb_array_length(evidence) from public.reports where id = '${rByD}'`);
  check(S, 'el archivo reportado de A (hold) se copió a report-evidence antes de borrarse', ev === '1', `evidence: ${ev}`);
  sql(`select (e->>'path') from public.reports r, jsonb_array_elements(r.evidence) e where r.id = '${rByD}'`).split('\n').filter(Boolean).forEach((p) => created.evidence.push(p));
  check(S, 'ningún archivo de A queda en dm-media (ni el reportado ni el libre)', objectsOf(conv).filter((n) => n.includes(`/${A.id}/`)).length === 0);
  const p = await runPurge([conv]);
  notes.push(`${S}: chat-media-purge → ${p.answer}`);
  const left = objectsOf(conv);
  check(S, 'el archivo de D retenido por el reporte NO se borra', left.some((n) => n.endsWith('/d-held.jpg')), `quedan: ${left.join(', ')}`);
  check(S, 'el archivo de D sin reporte sí se borra', !left.some((n) => n.endsWith('/d-free.jpg')), `quedan: ${left.join(', ')}`);
  check(S, 'la cola queda vacía para esa conversación (nada reintenta para siempre)', queueOf(conv).length === 0, `cola: ${queueOf(conv).join(', ')}`);
}

// ───────────────────────────── main ─────────────────────────────
async function cleanup() {
  for (const id of created.users) { try { await api('DELETE', `/auth/v1/admin/users/${id}`); } catch { /* already gone */ } }
  for (const conv of created.convs) {
    const names = objectsOf(conv);
    if (names.length) await api('DELETE', '/storage/v1/object/dm-media', { body: JSON.stringify({ prefixes: names }), headers: { 'Content-Type': 'application/json' } });
    sql(`delete from public.chat_media_purge_queue where path like '${conv}/%'`);
    sqlFixture(`delete from public.dm_conversations where id = '${conv}'`);
  }
  if (created.evidence.length) await api('DELETE', '/storage/v1/object/report-evidence', { body: JSON.stringify({ prefixes: created.evidence }), headers: { 'Content-Type': 'application/json' } });
  for (const id of created.reports) sqlFixture(`delete from public.reports where id = '${id}'`);
  for (const id of created.users) sqlFixture(`delete from public.security_logs where target_id = '${id}'`);
  for (const c of children) { try { c.kill('SIGTERM'); } catch { /* gone */ } }
}

let exitCode = 0;
try {
  const del = serve('supabase/functions/delete-account/index.ts', DEL_PORT);
  const purge = serve('supabase/functions/chat-media-purge/index.ts', PURGE_PORT, { PUSH_WEBHOOK_SECRET: PUSH_SECRET });
  await Promise.all([waitUp(DEL_PORT, del), waitUp(PURGE_PORT, purge)]);
  const migrated = sql(`select count(*) from pg_trigger where tgrelid = 'public.dm_conversations'::regclass and tgname = 'dm_conversations_enqueue_media' and not tgisinternal`) === '1';
  notes.push(`migración 304 aplicada en la base local: ${migrated ? 'SÍ' : 'NO'}`);
  for (const s of [s1, s2, s3]) {
    try { await s(); } catch (e) { check(s.name, 'el escenario corrió sin error', false, String(e.message ?? e)); }
  }
  for (const r of results) console.log(`${r.ok ? 'PASS' : 'FAIL'}  ${r.scenario.padEnd(24)} ${r.name}${r.ok ? '' : `  → ${r.detail}`}`);
  for (const n of notes) console.log(`nota: ${n}`);
  const failed = results.filter((r) => !r.ok).length;
  console.log(`\n${results.length - failed}/${results.length} comprobaciones cumplen lo esperado${failed ? ` · ${failed} NO` : ''}`);
  exitCode = failed ? 1 : 0;
} catch (e) {
  console.error('error en la prueba:', e.message ?? e);
  exitCode = 2;
} finally {
  await cleanup();
  const rest = {
    personas: created.users.length,
    objetosDmMedia: created.convs.reduce((n, c) => n + objectsOf(c).length, 0),
    colaDm: created.convs.reduce((n, c) => n + queueOf(c).length, 0),
  };
  console.log(`limpieza: personas creadas ${rest.personas} (borradas), objetos de dm-media que quedan ${rest.objetosDmMedia}, filas de cola que quedan ${rest.colaDm}`);
}
process.exit(exitCode);
