/**
 * JChat 3.0 — E6g / migración 306: prueba LOCAL de punta a punta de «la evidencia se guarda al reportar» (no al eliminar la cuenta) y de que las fotos
 * de Match rechazadas por explícitas dejan reporte y copia.
 *
 *   node supabase/scripts/test_306_e2e_local.mjs        # exit 1 si algo no cumple lo esperado
 *
 * Funciones REALES con Deno (delete-account, evidence-copy, moderate-match-photo), Storage y PostgREST locales, reportes con report_content y la sesión de
 * cada persona, borrados del autor con SU sesión. Lo único simulado es Google Vision (e2e_vision_stub.ts). La bóveda local está vacía, así que la prueba
 * llama a evidence-copy como lo haría el cron (con el secreto de la prueba).
 *
 * SEGURIDAD: solo el contenedor `supabase_db_jchat-local` y http://127.0.0.1:54321; las claves locales se firman con el secreto del Auth local y no se
 * imprimen. Al terminar borra lo que creó. No llama a purge_expired_messages() ni a retention_purge() (borrarían datos locales): van en test_306_local.sh.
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
  const email = `e306-${RUN}-${tag}@e6g.invalid`;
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

// ───────────────────────────── escenarios ─────────────────────────────
function newConversation(a, b) {
  const id = crypto.randomUUID();
  created.convs.push(id);
  sqlFixture(`insert into public.dm_conversations (id, user_a, user_b) values ('${id}', '${a.id}', '${b.id}')`);
  return id;
}
function addMessage(conv, sender, { media }) {
  const id = crypto.randomUUID();
  sqlFixture(`insert into public.dm_messages (id, conversation_id, sender_id, media_url, media_moderation) values ('${id}', '${conv}', '${sender.id}', '${media}', 'clear')`);
  return id;
}
async function newPost(author, media) {
  const id = crypto.randomUUID();
  sqlFixture(`insert into public.posts (id, user_id, caption, media_urls) values ('${id}', '${author.id}', 'e306', array['${media}'])`);
  created.posts.push(id);
  return id;
}

async function e1() {
  const S = 'E1 publicación borrada';
  const A = await newPerson('a1'); const B = await newPerson('b1');
  const file = await put(A, 'profile-media', `${A.id}/post.jpg`);
  const free = await put(A, 'profile-media', `${A.id}/free.jpg`);
  const post = await newPost(A, publicUrl('profile-media', file));
  const rep = await report(B, 'post', post);
  // La app (deletePost): borra la fila y luego el archivo, con la sesión del autor.
  const delRow = await api('DELETE', `/rest/v1/posts?id=eq.${post}`, { token: A.token });
  const delFile = await removeAs(A, 'profile-media', file);
  const delFree = await removeAs(A, 'profile-media', free);
  check(S, 'el autor borra publicación y archivo sin ver ningún error', delRow.status < 300 && delFile.status === 200, `${delRow.status}/${delFile.status}`);
  check(S, 'un archivo NO reportado se borra como siempre', delFree.status === 200 && !exists('profile-media', free));
  check(S, 'el archivo reportado no se puede borrar mientras no haya copia', exists('profile-media', file));
  await runCopy();
  check(S, 'hay copia en report-evidence, anotada en el reporte', copied(rep, file), JSON.stringify(evidenceOf(rep)));
  check(S, 'con la copia hecha y la publicación borrada, el original se limpia (sin huérfano)', !exists('profile-media', file));
  check(S, 'la cola queda vacía', pending(rep) === 0, String(pending(rep)));
}

async function e2() {
  const S = 'E2 historia que caduca';
  const A = await newPerson('a2'); const B = await newPerson('b2');
  const file = await put(A, 'profile-media', `${A.id}/story.jpg`);
  const id = crypto.randomUUID(); created.stories.push(id);
  sqlFixture(`insert into public.stories (id, user_id, media_url, expires_at) values ('${id}', '${A.id}', '${publicUrl('profile-media', file)}', now() + interval '1 hour')`);
  const rep = await report(B, 'story', id);
  sqlFixture(`update public.stories set expires_at = now() - interval '1 minute' where id = '${id}'`);
  notes.push(`${S}: al caducar, la fila y el archivo siguen (no hay purga de historias); la pérdida sería que el autor los borre`);
  await api('DELETE', `/rest/v1/stories?id=eq.${id}`, { token: A.token });
  await removeAs(A, 'profile-media', file);
  await runCopy();
  check(S, 'hay copia en report-evidence', copied(rep, file), JSON.stringify(evidenceOf(rep)));
}

async function e3() {
  const S = 'E3 avatar cambiado';
  const A = await newPerson('a3'); const B = await newPerson('b3');
  const old = await put(A, 'avatars', `${A.id}/1000.jpg`);
  sqlFixture(`update public.users set avatar_url = '${publicUrl('avatars', old)}' where id = '${A.id}'`);
  const rep = await report(B, 'user', A.id);
  const nuevo = await put(A, 'avatars', `${A.id}/2000.jpg`);
  sqlFixture(`update public.users set avatar_url = '${publicUrl('avatars', nuevo)}' where id = '${A.id}'`);
  notes.push(`${S}: cambiar de avatar no borra el anterior (la app nunca borra); la pérdida sería borrarlo por la API: ${exists('avatars', old) ? 'sigue' : 'ya no está'}`);
  await removeAs(A, 'avatars', old);
  await runCopy();
  check(S, 'hay copia en report-evidence del avatar reportado (no del nuevo)', copied(rep, old) && evidenceOf(rep).length === 1, JSON.stringify(evidenceOf(rep)));
}

async function e4() {
  const S = 'E4 foto del chat del local';
  const A = await newPerson('a4'); const B = await newPerson('b4');
  const biz = crypto.randomUUID(); const room = crypto.randomUUID(); const msg = crypto.randomUUID();
  created.businesses.push(biz);
  sqlFixture(`insert into public.businesses (id, owner_id, name, slug) values ('${biz}', '${B.id}', 'e306 ${RUN}', 'e306-${RUN}')`);
  sqlFixture(`insert into public.rooms (id, business_id, name) values ('${room}', '${biz}', 'e306')`);
  const file = await put(A, 'post-media', `${A.id}/chat.jpg`);
  sqlFixture(`insert into public.messages (id, room_id, user_id, body, type, media_url) values ('${msg}', '${room}', '${A.id}', '', 'photo', '${publicUrl('post-media', file)}')`);
  const rep = await report(B, 'message', msg);
  await removeAs(A, 'post-media', file);
  check(S, 'el autor no puede borrar el archivo antes de la copia', exists('post-media', file));
  await runCopy();
  check(S, 'hay copia en report-evidence', copied(rep, file), JSON.stringify(evidenceOf(rep)));
  check(S, 'el mensaje sigue en el chat: su original NO se limpia', exists('post-media', file));
}

async function e5() {
  const S = 'E5 DM, conversación caída';
  const A = await newPerson('a5'); const B = await newPerson('b5');
  const conv = newConversation(A, B);
  const file = await put(A, 'dm-media', `${conv}/${A.id}/x.jpg`);
  const msg = addMessage(conv, A, { media: file });
  const rep = await report(B, 'dm_message', msg);
  const d = await deleteAccount(B);
  await removeAs(A, 'dm-media', file);
  await runCopy();
  check(S, 'B elimina su cuenta (200) y la conversación cae', d.status === 200 && count(`select count(*) from public.dm_conversations where id = '${conv}'`) === 0, `${d.status}`);
  check(S, 'hay copia en report-evidence aunque A intente borrar su archivo', copied(rep, file), JSON.stringify(evidenceOf(rep)));
  check(S, 'sin conversación ni mensaje, el original se limpia', !exists('dm-media', file));
}

async function e6() {
  const S = 'E6 foto de Match explícita';
  const A = await newPerson('a6'); const B = await newPerson('b6');
  const file = await put(A, 'match-photos', `${A.id}/m.webp`, 'image/webp');
  const id = crypto.randomUUID();
  sqlFixture(`insert into public.match_photos (id, user_id, path, status) values ('${id}', '${A.id}', '${file}', 'pending')`);
  const r = await fetch(`http://127.0.0.1:${MOD_PORT}/`, { method: 'POST', headers: { 'x-push-secret': PUSH_SECRET, ...JSONH }, body: JSON.stringify({ photo_id: id }) });
  const out = await r.json().catch(() => ({}));
  check(S, 'moderate-match-photo la rechaza', r.status === 200 && out.status === 'rejected', `${r.status} ${JSON.stringify(out)}`);
  const rep = sql(`select id from public.reports where content_type = 'match_photo' and content_id = '${id}'`);
  check(S, 'hay un reporte automático: sexual_content, urgente, pendiente, sin reporter, contra quien la subió', !!rep && count(`select count(*) from public.reports where id = '${rep}' and reason = 'sexual_content' and priority = 'urgent' and status = 'pending' and reporter_id is null and reported_user_id = '${A.id}' and snapshot->>'media_url' = '${file}'`) === 1, rep || 'sin reporte');
  await api('DELETE', `/rest/v1/match_photos?id=eq.${id}`, { token: A.token });
  check(S, 'la persona borra la fila y NO puede borrar el original antes de la copia', count(`select count(*) from public.match_photos where id = '${id}'`) === 0 && (await removeAs(A, 'match-photos', file)).status === 200 && exists('match-photos', file));
  const other = await api('GET', `/storage/v1/object/authenticated/match-photos/${file}`, { token: B.token });
  check(S, 'otra persona no puede ver la foto rechazada', other.status >= 400, String(other.status));
  await runCopy();
  if (rep) {
    check(S, 'hay copia en report-evidence', copied(rep, file), JSON.stringify(evidenceOf(rep)));
  } else check(S, 'hay copia en report-evidence', false, 'sin reporte');
  check(S, 'después de la copia el original se borra de match-photos', !exists('match-photos', file));
  if (rep) {
    const e = evidenceOf(rep)[0];
    const anon = e ? (await api('GET', `/storage/v1/object/authenticated/report-evidence/${e.path}`, { token: ANON })).status : 0;
    const user = e ? (await api('GET', `/storage/v1/object/authenticated/report-evidence/${e.path}`, { token: A.token })).status : 0;
    check(S, 'report-evidence no la leen ni anon ni la propia persona', anon >= 400 && user >= 400, `${anon}/${user}`);
  }
}

async function e7() {
  const S = 'E7 cuenta eliminada antes';
  const A = await newPerson('a7'); const B = await newPerson('b7');
  const file = await put(A, 'profile-media', `${A.id}/post7.jpg`);
  const post = await newPost(A, publicUrl('profile-media', file));
  const rep = await report(B, 'post', post);
  const d = await deleteAccount(A);
  check(S, 'delete-account (antes de que corra la copia) responde 200', d.status === 200, `${d.status} ${d.text.slice(0, 120)}`);
  check(S, 'la copia queda hecha por delete-account (paso 3a)', copied(rep, file), JSON.stringify(evidenceOf(rep)));
  const w = await runCopy();
  await runCopy();
  check(S, 'la función de copia después no falla, no duplica y vacía la cola', (w.status === 200 || w.status === 0) && evidenceOf(rep).length === 1 && pending(rep) === 0, `${w.status} evidence ${evidenceOf(rep).length} cola ${pending(rep)}`);
}

async function e8() {
  const S = 'E8 Match, cuenta borrada antes';
  const A = await newPerson('a8');
  const file = await put(A, 'match-photos', `${A.id}/m.webp`, 'image/webp');
  const id = crypto.randomUUID();
  sqlFixture(`insert into public.match_photos (id, user_id, path, status) values ('${id}', '${A.id}', '${file}', 'pending')`);
  await fetch(`http://127.0.0.1:${MOD_PORT}/`, { method: 'POST', headers: { 'x-push-secret': PUSH_SECRET, ...JSONH }, body: JSON.stringify({ photo_id: id }) });
  const rep = sql(`select id from public.reports where content_type = 'match_photo' and content_id = '${id}'`);
  const d = await deleteAccount(A);
  check(S, 'delete-account (antes de la copia) responde 200', d.status === 200, `${d.status} ${d.text.slice(0, 120)}`);
  check(S, 'la foto de Match queda en report-evidence (paso 3a)', !!rep && copied(rep, file), rep ? JSON.stringify(evidenceOf(rep)) : 'sin reporte');
  check(S, 'el original se purga con la cuenta', !exists('match-photos', file));
  await runCopy();
  check(S, 'la cola se vacía sin duplicar', !!rep && pending(rep) === 0 && evidenceOf(rep).length === 1);
}

async function e9() {
  const S = 'E9 mismo nombre en dos carpetas';
  const A = await newPerson('a9'); const B = await newPerson('b9');
  const one = await put(A, 'profile-media', `${A.id}/a/x.jpg`);
  const two = await put(A, 'profile-media', `${A.id}/b/x.jpg`);
  const post = crypto.randomUUID();
  sqlFixture(`insert into public.posts (id, user_id, caption, media_urls) values ('${post}', '${A.id}', 'e306', array['${publicUrl('profile-media', one)}', '${publicUrl('profile-media', two)}'])`);
  created.posts.push(post);
  const rep = await report(B, 'post', post);
  await runCopy();
  check(S, 'las DOS quedan copiadas, en destinos distintos', copied(rep, one) && copied(rep, two) && new Set(evidenceOf(rep).map((e) => e.path)).size === 2, JSON.stringify(evidenceOf(rep).map((e) => e.path.split('/').slice(1).join('/'))));
  const C = await newPerson('c9');
  const three = await put(C, 'profile-media', `${C.id}/a/y.jpg`);
  const four = await put(C, 'profile-media', `${C.id}/b/y.jpg`);
  const post2 = crypto.randomUUID();
  sqlFixture(`insert into public.posts (id, user_id, caption, media_urls) values ('${post2}', '${C.id}', 'e306', array['${publicUrl('profile-media', three)}', '${publicUrl('profile-media', four)}'])`);
  created.posts.push(post2);
  const rep2 = await report(B, 'post', post2);
  const d = await deleteAccount(C);
  check(S, 'delete-account copia las dos', d.status === 200 && copied(rep2, three) && copied(rep2, four) && new Set(evidenceOf(rep2).map((e) => e.path)).size === 2, `${d.status} ${evidenceOf(rep2).length}`);
}

async function e10() {
  const S = 'E10 URL disfrazada';
  const A = await newPerson('a10'); const B = await newPerson('b10');
  const plain = await put(A, 'profile-media', `${A.id}/y.jpg`);
  const spaced = await put(A, 'profile-media', `${A.id}/my%20photo.jpg`); // el nombre del objeto es «my photo.jpg»
  const dotted = await put(A, 'profile-media', `${A.id}/z.jpg`);
  const rendered = await put(A, 'profile-media', `${A.id}/r.jpg`);
  const urls = [
    publicUrl('profile-media', `${A.id}/%79.jpg`),
    publicUrl('profile-media', spaced),
    publicUrl('profile-media', `${A.id}/q/%2e%2e//z.jpg`),
    `${API}/storage/v1/render/image/public/profile-media/${rendered}?width=100`,
  ];
  const post = crypto.randomUUID();
  sqlFixture(`insert into public.posts (id, user_id, caption, media_urls) values ('${post}', '${A.id}', 'e306', array[${urls.map((u) => `'${u}'`).join(',')}])`);
  created.posts.push(post);
  const rep = await report(B, 'post', post);
  await runCopy();
  const names = [plain, `${A.id}/my photo.jpg`, dotted, rendered];
  const missing = names.filter((n) => !copied(rep, n)).map((n) => n.split('/').pop());
  check(S, 'con %79, %20, ../ codificado y render/image la copia se hace igual', missing.length === 0, `faltan: ${missing.join(', ') || 'ninguna'}`);
}

// ───────────────────────────── E6h (migración 307) ─────────────────────────────
const has307 = () => sql(`select to_regprocedure('public.evidence_release_adult_nudity()') is not null`) === 't';
async function newAdmin() {
  const P = await newPerson(`adm${created.users?.length ?? Math.floor(Math.random() * 1e6)}x${Math.floor(Math.random() * 1e6)}`);
  sqlFixture(`insert into public.admin_roles (user_id, role) values ('${P.id}', 'super_admin')`);
  return P;
}
const rpc = (person, fn, args) => api('POST', `/rest/v1/rpc/${fn}`, { token: person.token, body: JSON.stringify(args), headers: JSONH });
/** Llama a una función de purga como lo haría su cron: con los ids de su cola. */
async function runPurge(port, table) {
  const ids = sql(`select id from public.${table} order by created_at limit 50`).split('\n').filter(Boolean);
  if (!ids.length) return { status: 0 };
  const r = await fetch(`http://127.0.0.1:${port}/`, { method: 'POST', headers: { 'x-push-secret': PUSH_SECRET, ...JSONH }, body: JSON.stringify({ ids }) });
  return { status: r.status, body: await r.text() };
}

async function e11() {
  const S = 'E11 rechazo manual con evidencia';
  const admin = await newAdmin(); const A = await newPerson('a11');
  for (const [code, reason] of [['admin_explicit', 'sexual_content'], ['admin_minor', 'child_safety']]) {
    const file = await put(A, 'match-photos', `${A.id}/${code}.webp`, 'image/webp');
    const id = crypto.randomUUID();
    sqlFixture(`insert into public.match_photos (id, user_id, path, status, needs_review) values ('${id}', '${A.id}', '${file}', 'pending', true)`);
    const r = await rpc(admin, 'admin_review_match_photo', { p_photo_id: id, p_approve: false, p_reason: code });
    const rep = sql(`select id from public.reports where content_type = 'match_photo' and content_id = '${id}' and reason = '${reason}'`);
    check(S, `${code}: reporte ${reason} y original retenido hasta la copia`, r.status < 300 && !!rep && pending(rep) === 1 && exists('match-photos', file), `${r.status}`);
    await runCopy();
    check(S, `${code}: copiada y después borrada de match-photos`, !!rep && copied(rep, file) && !exists('match-photos', file));
  }
  const file = await put(A, 'match-photos', `${A.id}/blur.webp`, 'image/webp');
  const id = crypto.randomUUID();
  sqlFixture(`insert into public.match_photos (id, user_id, path, status, needs_review) values ('${id}', '${A.id}', '${file}', 'pending', true)`);
  await rpc(admin, 'admin_review_match_photo', { p_photo_id: id, p_approve: false, p_reason: 'borrosa' });
  check(S, 'otro motivo: sin reporte ni copia pendiente', count(`select count(*) from public.reports where content_id = '${id}'`) === 0 && count(`select count(*) from public.evidence_copy_queue where path = '${file}'`) === 0);
}

async function e12() {
  const S = 'E12 reporte de persona en Match';
  const A = await newPerson('a12'); const B = await newPerson('b12'); const owner = await newPerson('o12');
  const biz = crypto.randomUUID();
  sqlFixture(`insert into public.businesses (id, owner_id, name, slug) values ('${biz}', '${owner.id}', 'e306', 'e306-${RUN}-12')`);
  created.businesses.push(biz);
  sqlFixture(`insert into public.matches (business_id, user_a, user_b) values ('${biz}', least('${A.id}'::uuid, '${B.id}'::uuid), greatest('${A.id}'::uuid, '${B.id}'::uuid))`);
  const file = await put(A, 'match-photos', `${A.id}/p.webp`, 'image/webp');
  const id = crypto.randomUUID();
  sqlFixture(`insert into public.match_photos (id, user_id, path, status) values ('${id}', '${A.id}', '${file}', 'approved')`);
  const r = await rpc(B, 'match_report', { p_business_id: biz, p_reported_user_id: A.id, p_reason: 'explicit', p_details: null });
  const rep = r.body;
  await runCopy();
  check(S, 'la foto aprobada se copia', r.status === 200 && copied(rep, file), `${r.status} ${JSON.stringify(r.body)}`);
  check(S, 'y el original sigue en su sitio', exists('match-photos', file));
}

async function e13() {
  const S = 'E13 desnudo adulto, 7 días';
  const admin = await newAdmin(); const A = await newPerson('a13');
  const file = await put(A, 'match-photos', `${A.id}/m.webp`, 'image/webp');
  const id = crypto.randomUUID();
  sqlFixture(`insert into public.match_photos (id, user_id, path, status) values ('${id}', '${A.id}', '${file}', 'pending')`);
  await fetch(`http://127.0.0.1:${MOD_PORT}/`, { method: 'POST', headers: { 'x-push-secret': PUSH_SECRET, ...JSONH }, body: JSON.stringify({ photo_id: id }) });
  const rep = sql(`select id from public.reports where content_type = 'match_photo' and content_id = '${id}'`);
  await runCopy();
  const copy = evidenceOf(rep)[0];
  const r = await rpc(admin, 'admin_resolve_report', { p_report_id: rep, p_resolution: 'adult_nudity' });
  check(S, 'el admin resuelve «desnudo adulto» y la copia sigue', r.status < 300 && !!copy && exists('report-evidence', copy.path), `${r.status} ${JSON.stringify(r.body)}`);
  sql(`select public.evidence_release_adult_nudity()`);
  check(S, 'antes de 7 días no se borra', evidenceOf(rep).length === 1);
  sqlFixture(`update public.reports set resolved_at = now() - interval '7 days 1 minute' where id = '${rep}'`);
  sql(`select public.evidence_release_adult_nudity()`);
  await runPurge(EVP_PORT, 'evidence_purge_queue');
  check(S, 'a los 7 días la copia desaparece de report-evidence', !exists('report-evidence', copy.path) && evidenceOf(rep).length === 0);
  check(S, 'no queda ningún objeto de esa foto en ningún bucket', count(`select count(*) from storage.objects where name like '%${A.id}%'`) === 0);
}

// ───────────────────────────── main ─────────────────────────────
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
  const del = serve('supabase/functions/delete-account/index.ts', DEL_PORT);
  const mod = serve('supabase/scripts/e2e_vision_stub.ts', MOD_PORT, { GOOGLE_VISION_API_KEY: 'local-stub', E2E_SAFESEARCH: JSON.stringify({ adult: 'VERY_LIKELY', racy: 'VERY_LIKELY', violence: 'UNLIKELY' }) });
  const ups = [waitUp(DEL_PORT, del), waitUp(MOD_PORT, mod)];
  if (hasQueue()) ups.push(waitUp(COPY_PORT, serve('supabase/functions/evidence-copy/index.ts', COPY_PORT)));
  await Promise.all(ups);
  notes.push(`migración 306 aplicada en la base local: ${hasQueue() ? 'SÍ' : 'NO'}`);
  if (has307()) ups.length && (await Promise.all([waitUp(EVP_PORT, serve('supabase/functions/evidence-purge/index.ts', EVP_PORT))]));
  for (const s of [e1, e2, e3, e4, e5, e6, e7, e8, e9, e10, ...(has307() ? [e11, e12, e13] : [])]) {
    try { await s(); } catch (e) { check(s.name, 'el escenario corrió sin error', false, String(e.message ?? e)); }
  }
  for (const r of results) console.log(`${r.ok ? 'PASS' : 'FAIL'}  ${r.scenario.padEnd(28)} ${r.name}${r.ok ? '' : `  → ${r.detail}`}`);
  for (const n of notes) console.log(`nota: ${n}`);
  const failed = results.filter((r) => !r.ok).length;
  console.log(`\n${results.length - failed}/${results.length} comprobaciones cumplen lo esperado${failed ? ` · ${failed} NO` : ''}`);
  exitCode = failed ? 1 : 0;
} catch (e) {
  console.error('error en la prueba:', e.message ?? e);
  exitCode = 2;
} finally {
  await cleanup();
}
process.exit(exitCode);
