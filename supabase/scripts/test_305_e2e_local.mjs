#!/usr/bin/env node
/**
 * JChat 3.0 — E6f / migración 305: prueba LOCAL de punta a punta de «la evidencia de un reporte automático de foto de DM no se pierde al eliminar la cuenta».
 *
 *   node supabase/scripts/test_305_e2e_local.mjs            # corre los escenarios y dice qué pasa (exit 1 si algo no cumple lo esperado)
 *
 * Nada simulado salvo el servicio externo: A envía una foto a B (Storage local, con la sesión de A); el veredicto de moderación se da llamando a la MISMA función
 * de base de datos que usa la Edge Function real (public.dm_photo_set_verdict, con service_role y puntuaciones de SafeSearch inventadas: no se llama a Google);
 * se arranca la Edge Function `delete-account` REAL (deno) y se elimina la cuenta con el JWT de la persona, como la app. `chat-media-purge` real procesa la cola.
 * Los reportes «antiguos» (sin ruta) se simulan quitando media_url del snapshot de un reporte creado localmente por la función.
 *
 * SEGURIDAD: solo toca el contenedor local `supabase_db_jchat-local` y http://127.0.0.1:54321; las claves locales se firman con el secreto JWT del contenedor de Auth
 * local y no se imprimen. Al terminar borra lo que creó (personas, archivos, reportes, cola) y dice lo que queda. NO llama a retention_purge() (borraría datos locales
 * viejos de otras tablas): la caducidad se prueba en test_305_local.sh dentro de una transacción con ROLLBACK.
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
  const email = `e305-${RUN}-${tag}@e6e.invalid`;
  const password = crypto.randomBytes(12).toString('hex') + 'Aa1!';
  const r = await api('POST', '/auth/v1/admin/users', { body: JSON.stringify({ email, password, email_confirm: true }), headers: { 'Content-Type': 'application/json' } });
  if (r.status >= 300) throw new Error(`create user ${tag}: ${r.status}`);
  const id = r.body.id;
  created.users.push(id);
  const s = await api('POST', '/auth/v1/token?grant_type=password', { token: ANON, body: JSON.stringify({ email, password }), headers: { 'Content-Type': 'application/json' } });
  if (s.status !== 200) throw new Error(`sign in ${tag}: ${s.status}`);
  sql(`update public.users set username = 'e305${RUN}${tag}' where id = '${id}'`);
  return { id, token: s.body.access_token, tag };
}

async function upload(person, conv, name, kind) {
  const p = `${conv}/${person.id}/${name}`;
  const ct = kind === 'voice' ? 'audio/mp4' : 'image/jpeg';
  const r = await api('POST', `/storage/v1/object/dm-media/${p}`, { token: person.token, body: Buffer.from(`e305 ${RUN} ${name}`), headers: { 'Content-Type': ct } });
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

// ───────────────────────────── helpers de E6f ─────────────────────────────
function addPhoto(conv, sender, media, body = null) {
  const id = crypto.randomUUID();
  sqlFixture(`insert into public.dm_messages (id, conversation_id, sender_id, body, media_url, media_moderation) values ('${id}', '${conv}', '${sender.id}', ${body === null ? 'null' : `'${body}'`}, '${media}', 'pending')`);
  return id;
}
async function verdict(msgId, status = 'rejected', scores = { adult: 'VERY_LIKELY', racy: 'VERY_LIKELY', violence: 'UNLIKELY' }) {
  const r = await api('POST', '/rest/v1/rpc/dm_photo_set_verdict', { body: JSON.stringify({ p_message_id: msgId, p_status: status, p_scores: scores }), headers: { 'Content-Type': 'application/json' } });
  if (r.status >= 300) throw new Error(`dm_photo_set_verdict: ${r.status} ${JSON.stringify(r.body)}`);
  const id = sql(`select id from public.reports where content_type = 'dm_message' and content_id = '${msgId}' order by created_at desc limit 1`);
  if (id) created.reports.push(id);
  return id;
}
const evidenceOf = (reportId) => sql(`select e->>'path' from public.reports r, jsonb_array_elements(r.evidence) e where r.id = '${reportId}'`).split('\n').filter(Boolean);
const inEvidenceBucket = (p) => count(`select count(*) from storage.objects where bucket_id = 'report-evidence' and name = '${p}'`) === 1;
async function readEvidenceAs(token, apikey, p) {
  const r = await fetch(`${API}/storage/v1/object/authenticated/report-evidence/${p}`, { headers: { apikey, Authorization: `Bearer ${token}` } });
  return r.status;
}

// ───────────────────────────── scenarios ─────────────────────────────
async function s4() {
  const S = 'S4 reporte automático NUEVO';
  const A = await newPerson('a4'); const B = await newPerson('b4');
  const conv = newConversation(A, B);
  const photo = await upload(A, conv, 'explicit.jpg', 'photo');
  const free = await upload(A, conv, 'free.jpg', 'photo');
  const bPhoto = await upload(B, conv, 'b.jpg', 'photo');
  const m = addPhoto(conv, A, photo); addPhoto(conv, A, free); addPhoto(conv, B, bPhoto);
  const rep = await verdict(m);
  check(S, 'existe el reporte automático en hold (sexual_content, pending)', count(`select count(*) from public.reports where id = '${rep}' and status = 'pending' and reason = 'sexual_content' and reporter_id is null`) === 1, rep);
  check(S, 'el snapshot guarda la ruta en media_url (la clave de los reportes de usuario)', sql(`select snapshot->>'media_url' from public.reports where id = '${rep}'`) === photo, sql(`select snapshot->>'media_url' from public.reports where id = '${rep}'`));
  const d = await deleteAccount(A);
  check(S, 'delete-account responde 200', d.status === 200, `${d.status} ${d.text.slice(0, 100)}`);
  const ev = evidenceOf(rep);
  evidenceOf(rep).forEach((p) => created.evidence.push(p));
  check(S, 'el reporte referencia la copia (reports.evidence)', ev.length === 1, `evidence: ${ev.length}`);
  check(S, 'la foto de A está en report-evidence', ev.length === 1 && inEvidenceBucket(ev[0]), ev.join(','));
  check(S, 'la carpeta de A en dm-media queda purgada (ni la reportada ni la libre)', objectsOf(conv).filter((n) => n.includes(`/${A.id}/`)).length === 0, objectsOf(conv).join(','));
  check(S, 'el reporte sobrevive con su snapshot', count(`select count(*) from public.reports where id = '${rep}' and snapshot->>'media_url' is not null`) === 1);
  if (ev.length === 1) {
    check(S, 'report-evidence es privado: anon y un usuario autenticado NO la leen', (await readEvidenceAs(ANON, ANON, ev[0])) >= 400 && (await readEvidenceAs(B.token, ANON, ev[0])) >= 400, `anon ${await readEvidenceAs(ANON, ANON, ev[0])} · autenticado ${await readEvidenceAs(B.token, ANON, ev[0])}`);
  }
  check(S, 'el bucket report-evidence no es público', sql(`select public from storage.buckets where id = 'report-evidence'`) === 'f');
  await runPurge([conv]);
  check(S, 'tras procesar la cola, lo de B se borra y nada de A sobra', objectsOf(conv).length === 0, objectsOf(conv).join(','));
}

async function s5() {
  const S = 'S5 reporte automático ANTIGUO (sin ruta)';
  const A = await newPerson('a5'); const B = await newPerson('b5');
  const conv = newConversation(A, B);
  const photo = await upload(A, conv, 'explicit.jpg', 'photo');
  const other = await upload(A, conv, 'other.jpg', 'photo');
  const m = addPhoto(conv, A, photo); addPhoto(conv, A, other);
  const rep = await verdict(m);
  sqlFixture(`update public.reports set snapshot = snapshot - 'media_url' where id = '${rep}'`); // como los reportes de antes de la 305
  check(S, 'el reporte «antiguo» no tiene ruta (solo conversation_id y la marca media)', count(`select count(*) from public.reports where id = '${rep}' and snapshot->>'media_url' is null and snapshot->>'conversation_id' is not null and snapshot->'media' is not null`) === 1);
  const d = await deleteAccount(A);
  check(S, 'delete-account responde 200', d.status === 200, `${d.status} ${d.text.slice(0, 100)}`);
  const ev = evidenceOf(rep); ev.forEach((p) => created.evidence.push(p));
  check(S, 'la red de seguridad copia a report-evidence los 2 archivos de A de esa conversación', ev.length === 2 && ev.every(inEvidenceBucket), `evidence: ${ev.length}`);
  check(S, 'la carpeta de A en dm-media queda purgada', objectsOf(conv).filter((n) => n.includes(`/${A.id}/`)).length === 0);
}

async function s6() {
  const S = 'S6 elimina la cuenta la OTRA persona';
  const A = await newPerson('a6'); const B = await newPerson('b6');
  const conv = newConversation(A, B);
  const photo = await upload(A, conv, 'explicit.jpg', 'photo');
  const bFile = await upload(B, conv, 'b.jpg', 'photo');
  const m = addPhoto(conv, A, photo); addPhoto(conv, B, bFile);
  const rep = await verdict(m);
  const d = await deleteAccount(B);
  check(S, 'delete-account (de B) responde 200', d.status === 200, `${d.status} ${d.text.slice(0, 100)}`);
  check(S, 'la conversación cae en cascada y el reporte sobrevive', count(`select count(*) from public.dm_conversations where id = '${conv}'`) === 0 && count(`select count(*) from public.reports where id = '${rep}'`) === 1);
  const p = await runPurge([conv]);
  notes.push(`${S}: chat-media-purge → ${p.answer}`);
  const left = objectsOf(conv);
  check(S, 'la foto de A (reportada, A sigue con cuenta) NO se borra: queda en su sitio', left.some((n) => n.endsWith('/explicit.jpg')), left.join(','));
  check(S, 'lo de B sí se borró', !left.some((n) => n.endsWith('/b.jpg')), left.join(','));
  check(S, 'la cola no se queda con filas para siempre', queueOf(conv).length === 0, queueOf(conv).join(','));
}

async function s7() {
  const S = 'S7 los dos, uno tras otro';
  const A = await newPerson('a7'); const B = await newPerson('b7');
  const conv = newConversation(A, B);
  const photo = await upload(A, conv, 'explicit.jpg', 'photo');
  const bFile = await upload(B, conv, 'b.jpg', 'photo');
  const m = addPhoto(conv, A, photo); addPhoto(conv, B, bFile);
  const rep = await verdict(m);
  const d1 = await deleteAccount(A);
  const ev = evidenceOf(rep); ev.forEach((p) => created.evidence.push(p));
  check(S, 'A elimina su cuenta: 200 y la foto queda en report-evidence', d1.status === 200 && ev.length === 1 && inEvidenceBucket(ev[0]), `${d1.status} evidence ${ev.length}`);
  const d2 = await deleteAccount(B);
  check(S, 'después B elimina la suya: 200', d2.status === 200, `${d2.status} ${d2.text.slice(0, 100)}`);
  await runPurge([conv]);
  check(S, 'la copia sigue en report-evidence y el reporte la referencia', ev.length === 1 && inEvidenceBucket(ev[0]) && evidenceOf(rep).length === 1);
  check(S, 'no queda nada de la conversación en dm-media', objectsOf(conv).length === 0, objectsOf(conv).join(','));
}

async function s8() {
  const S = 'S8 reporte resuelto';
  // (a) ordinario: motivo «other», resuelto como no_action → se libera, no se copia. (b) grave: sexual_content resuelto como no_action → sigue en hold un año, se copia.
  const A = await newPerson('a8'); const B = await newPerson('b8');
  const conv = newConversation(A, B);
  const pOrd = await upload(A, conv, 'ordinary.jpg', 'photo');
  const pGrave = await upload(A, conv, 'grave.jpg', 'photo');
  const mOrd = addPhoto(conv, A, pOrd); const mGrave = addPhoto(conv, A, pGrave);
  const rGrave = await verdict(mGrave);
  const rOrd = crypto.randomUUID(); created.reports.push(rOrd);
  sqlFixture(`insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, snapshot, priority, status) values ('${rOrd}', null, '${A.id}', 'dm_message', '${mOrd}', 'other', jsonb_build_object('conversation_id', '${conv}', 'media_url', '${pOrd}'), 'normal', 'pending')`);
  sqlFixture(`update public.reports set status = 'resolved', resolution = 'no_action', resolved_at = now() where id in ('${rOrd}', '${rGrave}')`);
  const d = await deleteAccount(A);
  check(S, 'delete-account responde 200', d.status === 200, `${d.status} ${d.text.slice(0, 100)}`);
  evidenceOf(rOrd).concat(evidenceOf(rGrave)).forEach((p) => created.evidence.push(p));
  check(S, 'el reporte ordinario resuelto se libera: no se copia nada', evidenceOf(rOrd).length === 0, `evidence: ${evidenceOf(rOrd).length}`);
  check(S, 'el reporte grave (sexual_content) resuelto sigue en hold: se copia', evidenceOf(rGrave).length === 1 && inEvidenceBucket(evidenceOf(rGrave)[0]), `evidence: ${evidenceOf(rGrave).length}`);
  check(S, 'la carpeta de A en dm-media queda purgada', objectsOf(conv).filter((n) => n.includes(`/${A.id}/`)).length === 0);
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
  const migrated = sql(`select count(*) from pg_proc where proname = 'dm_photo_set_verdict' and prosrc like '%v_media%'`) === '1';
  notes.push(`migración 305 aplicada en la base local: ${migrated ? 'SÍ' : 'NO'}`);
  for (const s of [s4, s5, s6, s7, s8]) {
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
