/**
 * JChat 3.0 — E6j / migración 308: con los límites puestos, publicar, historia, avatar, portada, foto y nota de voz en sala y en DM y foto de Match siguen
 * funcionando; y lo que se pasa del límite responde un error claro. Contra Storage y PostgREST LOCALES, con la sesión de cada persona y las mismas columnas
 * que escriben la app y la web. No prueba la interfaz.
 *
 *   node supabase/scripts/test_308_flows_local.mjs        # exit 1 si algo no cumple
 *
 * SEGURIDAD: solo `supabase_db_jchat-local` y http://127.0.0.1:54321; las claves se firman con el secreto del Auth local y no se imprimen. Borra lo que crea.
 */
import { execFileSync } from 'node:child_process';
import crypto from 'node:crypto';

const DB = 'supabase_db_jchat-local';
const AUTH = 'supabase_auth_jchat-local';
const API = 'http://127.0.0.1:54321';
const DOCKER = '/Applications/Docker.app/Contents/Resources/bin/docker';
/** La forma de las direcciones de producción: el guard de fotos de sala exige ese host (la dirección no se pide nunca). */
const PROD = 'https://klfsgcfoahdtkojyqspd.supabase.co/storage/v1/object/public';
const env = { ...process.env, DOCKER_HOST: `unix://${process.env.HOME}/.docker/run/docker.sock` };
const sql = (q) => execFileSync(DOCKER, ['exec', '-i', DB, 'psql', '-U', 'postgres', '-d', 'postgres', '-At', '-v', 'ON_ERROR_STOP=1', '-c', q], { env, encoding: 'utf8' }).trim();

const secret = execFileSync(DOCKER, ['exec', AUTH, 'printenv', 'GOTRUE_JWT_SECRET'], { env, encoding: 'utf8' }).trim();
const b64 = (b) => Buffer.from(b).toString('base64url');
function signKey(role) {
  const h = b64(JSON.stringify({ alg: 'HS256', typ: 'JWT' }));
  const p = b64(JSON.stringify({ iss: 'supabase-demo', role, exp: Math.floor(Date.now() / 1000) + 3600 }));
  return `${h}.${p}.${crypto.createHmac('sha256', secret).update(`${h}.${p}`).digest('base64url')}`;
}
const ANON = signKey('anon');
const SERVICE = signKey('service_role');
const RUN = crypto.randomBytes(3).toString('hex');
const results = [];
const check = (name, ok, detail = '') => results.push({ name, ok: !!ok, detail });

async function api(method, p, { token = SERVICE, body, headers = {} } = {}) {
  const res = await fetch(`${API}${p}`, { method, headers: { apikey: ANON, Authorization: `Bearer ${token}`, ...headers }, body });
  const text = await res.text();
  let json = null;
  try { json = text ? JSON.parse(text) : null; } catch { json = text; }
  return { status: res.status, body: json };
}
const JSONH = { 'Content-Type': 'application/json', Prefer: 'return=representation' };

const people = [];
async function newPerson(tag) {
  const email = `e308-${RUN}-${tag}@e6j.invalid`;
  const password = crypto.randomBytes(12).toString('hex') + 'Aa1!';
  const r = await api('POST', '/auth/v1/admin/users', { body: JSON.stringify({ email, password, email_confirm: true }), headers: JSONH });
  if (r.status >= 300) throw new Error(`create user ${tag}: ${r.status}`);
  const s = await api('POST', '/auth/v1/token?grant_type=password', { token: ANON, body: JSON.stringify({ email, password }), headers: JSONH });
  if (s.status !== 200) throw new Error(`sign in ${tag}: ${s.status}`);
  const person = { id: r.body.id, token: s.body.access_token, objects: [] };
  people.push(person);
  return person;
}
async function upload(person, bucket, name, type = 'image/jpeg') {
  const r = await api('POST', `/storage/v1/object/${bucket}/${name}`, { token: person.token, body: Buffer.from(`e308 ${name}`), headers: { 'Content-Type': type } });
  person.objects.push([bucket, name]);
  return r.status < 300 ? name : `__upload_failed_${r.status}`;
}
const insert = (person, table, row) => api('POST', `/rest/v1/${table}`, { token: person.token, body: JSON.stringify(row), headers: JSONH });
const update = (person, table, filter, patch) => api('PATCH', `/rest/v1/${table}?${filter}`, { token: person.token, body: JSON.stringify(patch), headers: JSONH });
async function ok(name, promise) {
  const r = await promise;
  check(name, r.status < 300 && Array.isArray(r.body) && r.body.length === 1, `${r.status} ${JSON.stringify(r.body).slice(0, 200)}`);
}
async function rejected(name, constraint, promise) {
  const r = await promise;
  check(name, r.status === 400 && r.body?.code === '23514' && String(r.body?.message).includes(`"${constraint}"`), `${r.status} ${JSON.stringify(r.body).slice(0, 200)}`);
}

const biz = crypto.randomUUID();
const room = crypto.randomUUID();
const conv = crypto.randomUUID();
let failed = 0;
try {
  if (sql(`select count(*) from pg_constraint where conname = 'posts_media_url_too_long'`) !== '1') throw new Error('la 308 no está aplicada en la base local');
  const a = await newPerson('a');
  const b = await newPerson('b');
  sql(`set session_replication_role = replica;
    insert into public.businesses (id, owner_id, name, slug, status, plan) values ('${biz}', '${a.id}', 'v308', 'v308-${RUN}', 'verified', 'business');
    insert into public.rooms (id, business_id, name, is_main) values ('${room}', '${biz}', 'main', true);
    insert into public.dm_conversations (id, user_a, user_b) values ('${conv}', '${a.id < b.id ? a.id : b.id}', '${a.id < b.id ? b.id : a.id}')`);
  const file = (ext) => `${Date.now()}-${crypto.randomBytes(4).toString('hex')}.${ext}`;

  const photos = [];
  for (let i = 0; i < 4; i++) photos.push(`${PROD}/post-media/${await upload(a, 'post-media', `${a.id}/${file('jpg')}`)}`);
  await ok('publicar con 4 fotos (máximo de la app y la web)', insert(a, 'posts', { user_id: a.id, caption: 'e308', media_urls: photos, geotag: null }));
  const story = await upload(a, 'profile-media', `${a.id}/${file('jpg')}`);
  await ok('historia', insert(a, 'stories', { user_id: a.id, media_url: `${PROD}/profile-media/${story}` }));
  const avatar = await upload(a, 'avatars', `${a.id}/${file('jpg')}`);
  await ok('avatar', update(a, 'users', `id=eq.${a.id}`, { avatar_url: `${PROD}/avatars/${avatar}` }));
  const cover = await upload(a, 'covers', `${a.id}/${file('jpg')}`);
  await ok('portada', update(a, 'users', `id=eq.${a.id}`, { cover_url: `${PROD}/covers/${cover}` }));
  const photo = await upload(a, 'post-media', `${a.id}/${file('jpg')}`);
  await ok('foto en la sala', insert(a, 'messages', { room_id: room, user_id: a.id, body: '', type: 'photo', media_url: `${PROD}/post-media/${photo}`, metadata: {}, is_system: false }));
  const voice = await upload(a, 'voice-notes', `room/${room}/${a.id}/${file('m4a')}`, 'audio/mp4');
  await ok('nota de voz en la sala', insert(a, 'messages', { room_id: room, user_id: a.id, body: '', type: 'voice', media_url: voice, metadata: { duration_s: 3 }, is_system: false }));
  const dmPhoto = await upload(a, 'dm-media', `${conv}/${a.id}/${file('jpg')}`);
  await ok('foto en un DM', insert(a, 'dm_messages', { conversation_id: conv, sender_id: a.id, body: '', media_url: dmPhoto }));
  const dmVoice = await upload(a, 'dm-media', `${conv}/${a.id}/${file('m4a')}`, 'audio/mp4');
  await ok('nota de voz en un DM', insert(a, 'dm_messages', { conversation_id: conv, sender_id: a.id, body: '', voice_url: dmVoice, voice_duration_s: 3 }));
  const match = await upload(a, 'match-photos', `${a.id}/${file('jpg')}`);
  await ok('foto de Match', insert(a, 'match_photos', { user_id: a.id, path: match, sort: 0, status: 'pending' }));

  const long = `${PROD}/post-media/${a.id}/${'a'.repeat(2100)}.jpg`;
  await rejected('rechazo: publicación con una dirección larga', 'posts_media_url_too_long', insert(a, 'posts', { user_id: a.id, media_urls: [long] }));
  await rejected('rechazo: publicación con 11 fotos', 'posts_media_urls_too_many_media', insert(a, 'posts', { user_id: a.id, media_urls: Array(11).fill(photos[0]) }));
  await rejected('rechazo: historia', 'stories_media_url_too_long', insert(a, 'stories', { user_id: a.id, media_url: long }));
  await rejected('rechazo: avatar', 'users_avatar_url_too_long', update(a, 'users', `id=eq.${a.id}`, { avatar_url: long }));
  await rejected('rechazo: metadata enorme en la sala', 'messages_metadata_too_large', insert(a, 'messages', { room_id: room, user_id: a.id, body: 'x', type: 'text', metadata: { k: 'a'.repeat(20000) } }));
} catch (e) {
  check('la prueba termina', false, e.message);
} finally {
  for (const p of people) for (const [bucket, name] of p.objects) await api('DELETE', `/storage/v1/object/${bucket}`, { body: JSON.stringify({ prefixes: [name] }), headers: JSONH });
  const ids = people.map((p) => `'${p.id}'`).join(',') || `'00000000-0000-0000-0000-000000000000'`;
  sql(`set session_replication_role = replica;
    delete from public.messages where room_id = '${room}'; delete from public.dm_messages where conversation_id = '${conv}';
    delete from public.dm_conversations where id = '${conv}'; delete from public.rooms where id = '${room}'; delete from public.businesses where id = '${biz}';
    delete from public.posts where user_id in (${ids}); delete from public.stories where user_id in (${ids}); delete from public.match_photos where user_id in (${ids});
    delete from public.notifications where user_id in (${ids}); delete from public.users where id in (${ids}); delete from auth.users where id in (${ids})`);
  const left = sql(`select (select count(*) from public.users where id in (${ids})) || ' personas, ' || (select count(*) from storage.objects where owner_id in (${ids})) || ' objetos'`);
  for (const r of results) { if (!r.ok) failed++; console.log(`${r.ok ? '  ✓' : '  ✗'} ${r.name}${r.ok ? '' : ` [${r.detail}]`}`); }
  console.log(`\n${results.length - failed}/${results.length} comprobaciones cumplen lo esperado · quedan: ${left}`);
  process.exit(failed ? 1 : 0);
}
