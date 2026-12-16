/**
 * E6l · 310, extremo a extremo LOCAL: el recorrido de evidence_copy_done no termina (publicaciones señuelo), el original se queda, y el barrido lo
 * borra con la edge function evidence-copy REAL (Deno), sin desplegar nada. Personas y archivos propios, que se limpian al final.
 *   node supabase/scripts/test_310_e2e_local.mjs      (con 306-310 aplicadas y SIN secreto push_webhook_secret en la base local)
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
const DEL_PORT = 8491;
const COPY_PORT = 8493;
const EVP_PORT = 8496;
const MOD_PORT = 8494;
if (!DB.includes('local')) throw new Error('REFUSING: not a local container');
const env = { ...process.env, PATH: `/Applications/Docker.app/Contents/Resources/bin:${process.env.PATH}`, DOCKER_HOST: `unix://${process.env.HOME}/.docker/run/docker.sock` };

const sql = (q) => execFileSync(DOCKER, ['exec', '-i', DB, 'psql', '-U', 'postgres', '-d', 'postgres', '-At', '-F', '|', '-v', 'ON_ERROR_STOP=1', '-c', q], { env, encoding: 'utf8' }).trim();
const sqlFixture = (q) => sql(`set session_replication_role = replica; ${q}`);
const count = (q) => Number(sql(q));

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

const created = { users: [], convs: [], businesses: [], posts: [], stories: [] };
const results = [];
const notes = [];
const check = (scenario, name, ok, detail = '') => results.push({ scenario, name, ok: !!ok, detail });

async function api(method, p, { token = SERVICE, apikey = ANON, body, headers = {} } = {}) {
  const res = await fetch(`${API}${p}`, { method, headers: { apikey, Authorization: `Bearer ${token}`, ...headers }, body });
  const text = await res.text();
  let json = null;
  try { json = text ? JSON.parse(text) : null; } catch { json = text; }
  return { status: res.status, body: json };
}
const JSONH = { 'Content-Type': 'application/json' };

async function newPerson(tag) {
  const email = `e310-${RUN}-${tag}@e6l.invalid`;
  const password = crypto.randomBytes(12).toString('hex') + 'Aa1!';
  const r = await api('POST', '/auth/v1/admin/users', { body: JSON.stringify({ email, password, email_confirm: true }), headers: JSONH });
  if (r.status >= 300) throw new Error(`create user ${tag}: ${r.status}`);
  const id = r.body.id;
  created.users.push(id);
  const s = await api('POST', '/auth/v1/token?grant_type=password', { token: ANON, body: JSON.stringify({ email, password }), headers: JSONH });
  if (s.status !== 200) throw new Error(`sign in ${tag}: ${s.status}`);
  sql(`update public.users set username = 'e306${RUN}${tag}' where id = '${id}'`);
  return { id, token: s.body.access_token, tag };
}

async function put(person, bucket, name, type = 'image/jpeg') {
  const r = await api('POST', `/storage/v1/object/${bucket}/${name}`, { token: person.token, body: Buffer.from(`e306 ${RUN} ${name}`), headers: { 'Content-Type': type } });
  if (r.status >= 300) throw new Error(`upload ${bucket}/${name}: ${r.status} ${JSON.stringify(r.body)}`);
  return name;
}
const publicUrl = (bucket, name) => `${API}/storage/v1/object/public/${bucket}/${name}`;
/** Lo que hace la app: storage.from(bucket).remove([path]) con la sesión de la persona. */
const removeAs = (person, bucket, name) => api('DELETE', `/storage/v1/object/${bucket}`, { token: person.token, body: JSON.stringify({ prefixes: [name] }), headers: JSONH });
const exists = (bucket, name) => count(`select count(*) from storage.objects where bucket_id = '${bucket}' and name = '${name}'`) === 1;

async function report(person, type, contentId, reason = 'harassment') {
  const r = await api('POST', '/rest/v1/rpc/report_content', { token: person.token, body: JSON.stringify({ p_content_type: type, p_content_id: contentId, p_reason: reason, p_details: null }), headers: JSONH });
  if (r.status !== 200) throw new Error(`report_content(${type}): ${r.status} ${JSON.stringify(r.body)}`);
  return r.body;
}

const hasQueue = () => sql(`select to_regclass('public.evidence_copy_queue') is not null`) === 't';
const pending = (reportId) => (hasQueue() ? count(`select count(*) from public.evidence_copy_queue where report_id = '${reportId}'`) : 0);
/** Como el cron evidence_copy_retry: manda a la función los ids pendientes. Sin la 306 no hay nada que mandar. */
async function runCopy() {
  if (!hasQueue()) return { status: 0 };
  const ids = sql(`select id from public.evidence_copy_queue order by created_at limit 50`).split('\n').filter(Boolean);
  const r = await fetch(`http://127.0.0.1:${COPY_PORT}/`, { method: 'POST', headers: { 'x-push-secret': PUSH_SECRET, ...JSONH }, body: JSON.stringify({ ids }) });
  return { status: r.status, text: await r.text() };
}

const evidenceOf = (reportId) => sql(`select coalesce(e->>'path','') || chr(9) || coalesce(e->>'src_path','') from public.reports r, jsonb_array_elements(r.evidence) e where r.id = '${reportId}'`).split('\n').filter(Boolean).map((l) => ({ path: l.split('\t')[0], src: l.split('\t')[1] }));
/** ¿Hay copia de `src` anotada en el reporte Y el objeto existe en report-evidence? */
function copied(reportId, src) {
  const e = evidenceOf(reportId).find((x) => x.src === src);
  return !!e && exists('report-evidence', e.path);
}

async function deleteAccount(person) {
  const r = await fetch(`http://127.0.0.1:${DEL_PORT}/`, { method: 'POST', headers: { Authorization: `Bearer ${person.token}`, ...JSONH }, body: '{}' });
  return { status: r.status, text: await r.text() };
}

const children = [];
function serve(file, port, extra = {}) {
  const child = spawn('deno', ['run', '-A', '--no-check', path.join(ROOT, file)], {
    cwd: ROOT,
    env: { ...env, DENO_SERVE_ADDRESS: `tcp:127.0.0.1:${port}`, SUPABASE_URL: API, SB_PUBLISHABLE_KEY: ANON, SB_SECRET_KEY: SERVICE, PUSH_WEBHOOK_SECRET: PUSH_SECRET, ...extra },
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

// ───────────────────────────── escenario ─────────────────────────────
async function newPost(author, media) {
  const id = crypto.randomUUID();
  sqlFixture(`insert into public.posts (id, user_id, caption, media_urls) values ('${id}', '${author.id}', 'e310', array['${media}'])`);
  created.posts.push(id);
  return id;
}

async function e1() {
  const S = 'original retenido';
  if (sql(`select count(*) from vault.secrets where name = 'push_webhook_secret'`) !== '0') throw new Error('REFUSING: la base local tiene el secreto y el barrido llamaría a una URL real');
  const A = await newPerson('a'); const B = await newPerson('b'); const C = await newPerson('c');
  const file = await put(A, 'profile-media', `${A.id}/held.jpg`);
  const used = await put(A, 'profile-media', `${A.id}/used.jpg`);
  const post = await newPost(A, publicUrl('profile-media', file));
  const post2 = await newPost(A, publicUrl('profile-media', used));
  await newPost(A, publicUrl('profile-media', used));  // otra publicación que sigue usando «used»
  const rep = await report(B, 'post', post);
  const rep2 = await report(B, 'post', post2);
  // 500 publicaciones señuelo, todas distintas, y los autores borran las publicaciones reportadas antes de que se copie
  sqlFixture(`insert into public.posts (user_id, caption, media_urls) select '${C.id}', 'e310-senuelo', array(select left('https://h/' || g || '-' || k || '/' || repeat('%41/', 600), 2048) from generate_series(1, 10) k) from generate_series(1, 500) g`);
  sqlFixture(`delete from public.posts where id in ('${post}', '${post2}')`);
  const t0 = Date.now(); await runCopy(); const ms = Date.now() - t0;
  check(S, 'bajo ataque la copia queda anotada', copied(rep, file) && copied(rep2, used));
  check(S, 'y el original se conserva (recorrido cortado)', exists('profile-media', file) && exists('profile-media', used) && pending(rep) === 0);
  sqlFixture(`update public.reports set evidence_copied_at = now() - interval '11 minutes' where id in ('${rep}', '${rep2}')`);
  const t1 = Date.now(); const n = sql(`select public.evidence_orphan_sweep()`); const ms2 = Date.now() - t1;
  check(S, 'el barrido encola solo el que nadie usa', n === '1' && pending(rep) === 1 && pending(rep2) === 0, `${n}`);
  const t2 = Date.now(); const r = await runCopy(); const ms3 = Date.now() - t2;
  check(S, 'evidence-copy (sin cambios) borra el original', !exists('profile-media', file), `${r.status} ${r.text}`);
  check(S, 'el original en uso sigue', exists('profile-media', used));
  check(S, 'la copia sigue en report-evidence y la cola queda vacía', copied(rep, file) && pending(rep) === 0);
  notes.push(`tiempos: copia cortada (2 filas) ${ms} ms; barrido ${ms2} ms; borrado con evidence-copy ${ms3} ms`);
  sqlFixture(`delete from public.posts where caption = 'e310-senuelo'`);
}

async function cleanup() {
  const reports = created.users.length
    ? sql(`select id from public.reports where reported_user_id = any(array[${created.users.map((u) => `'${u}'`).join(',')}]::uuid[]) or reporter_id = any(array[${created.users.map((u) => `'${u}'`).join(',')}]::uuid[]) or snapshot->>'media_url' like '%e306%' or snapshot::text ~ '(${created.users.join('|')})'`).split('\n').filter(Boolean)
    : [];
  for (const id of created.users) { try { await api('DELETE', `/auth/v1/admin/users/${id}`); } catch { /* gone */ } }
  const evidence = sql(`select name from storage.objects o where bucket_id = 'report-evidence' and exists (select 1 from public.reports r where split_part(o.name,'/',1) = r.id::text and (r.reported_user_id is null or r.reporter_id is null))`).split('\n').filter((n) => reports.includes(n.split('/')[0]));
  const del = async (bucket, names) => { if (names.length) await api('DELETE', `/storage/v1/object/${bucket}`, { body: JSON.stringify({ prefixes: names }), headers: JSONH }); };
  await del('report-evidence', evidence);
  for (const id of reports) sqlFixture(`delete from public.reports where id = '${id}'`);
  if (hasQueue()) sql(`delete from public.evidence_copy_queue where report_id not in (select id from public.reports)`);
  const users = created.users.map((u) => `'${u}'`).join(',');
  for (const bucket of ['profile-media', 'avatars', 'post-media', 'match-photos', 'dm-media']) {
    const names = sql(`select name from storage.objects where bucket_id = '${bucket}' and (split_part(name,'/',1) = any(array[${users}]) or split_part(name,'/',2) = any(array[${users}]))`).split('\n').filter(Boolean);
    await del(bucket, names);
  }
  // los originales huérfanos quedan además en la cola de purga (red de seguridad): se quitan las filas de estas cuentas
  for (const u of created.users) sql(`delete from public.chat_media_purge_queue where path like '%${u}%'`);
  for (const c of created.convs) { sql(`delete from public.chat_media_purge_queue where path like '${c}/%'`); sqlFixture(`delete from public.dm_conversations where id = '${c}'`); }
  for (const b of created.businesses) { sqlFixture(`delete from public.messages where room_id in (select id from public.rooms where business_id = '${b}')`); sqlFixture(`delete from public.rooms where business_id = '${b}'`); sqlFixture(`delete from public.businesses where id = '${b}'`); }
  for (const p of created.posts) sqlFixture(`delete from public.posts where id = '${p}'`);
  for (const s of created.stories) sqlFixture(`delete from public.stories where id = '${s}'`);
  for (const c of children) { try { c.kill('SIGTERM'); } catch { /* gone */ } }
  console.log(`limpieza: ${created.users.length} personas y ${reports.length} reportes borrados; objetos de prueba que quedan: ${count(`select count(*) from storage.objects where name ~ '(${created.users.join('|')})'`)}`);
}

let exitCode = 0;
try {
  await waitUp(COPY_PORT, serve('supabase/functions/evidence-copy/index.ts', COPY_PORT));
  try { await e1(); } catch (e) { check('original retenido', 'el escenario corrió sin error', false, String(e.message ?? e)); }
  for (const r of results) console.log(`${r.ok ? 'PASS' : 'FAIL'}  ${r.scenario.padEnd(20)} ${r.name}${r.ok ? '' : `  → ${r.detail}`}`);
  for (const n of notes) console.log(`nota: ${n}`);
  const failed = results.filter((r) => !r.ok).length;
  console.log(`\n${results.length - failed}/${results.length} comprobaciones cumplen lo esperado${failed ? ` · ${failed} NO` : ''}`);
  exitCode = failed ? 1 : 0;
} catch (e) {
  console.error('error en la prueba:', e.message ?? e);
  exitCode = 2;
} finally {
  sqlFixture(`delete from public.posts where caption = 'e310-senuelo'`);
  await cleanup();
  sql(`delete from private.orphan_file_checks where report_id not in (select id from public.reports)`);
}
process.exit(exitCode);
