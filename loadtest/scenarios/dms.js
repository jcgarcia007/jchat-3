// Flow — DMs: open the DM tab and one conversation, send a message. LOCAL ONLY. Data: seed-scale.sql (5–10 conversations per person).
//   the list exactly as services/dms.ts builds it: conversations → public_profiles → for EACH conversation its last message and its
//   unread count (2 requests per conversation) · open one conversation (50 messages) · send one (insert + select, then last_message_at)
//   think time 5–10 s.
import http from 'k6/http';
import { check, sleep } from 'k6';
import { API, VUS, flowHeaders, flowIndex, flowOptions, userId } from '../lib/common.js';

export const options = flowOptions(VUS, {
  http_req_failed: ['rate<0.01'],
  'http_req_duration{name:dm_list}': ['p(95)<500'],
  'http_req_duration{name:dm_last}': ['p(95)<500'],
  'http_req_duration{name:dm_unread}': ['p(95)<500'],
  'http_req_duration{name:dm_open}': ['p(95)<500'],
  'http_req_duration{name:dm_send}': ['p(95)<500'],
});

export default function () {
  const h = flowHeaders();
  const me = userId(flowIndex());
  const l = http.get(`${API}/rest/v1/dm_conversations?select=*&or=(user_a.eq.${me},user_b.eq.${me})&order=last_message_at.desc.nullslast`, { headers: h, tags: { name: 'dm_list' } });
  if (!check(l, { 'list 200': (r) => r.status === 200 })) { sleep(5); return; }
  const convs = l.json();
  const others = convs.map((c) => (c.user_a === me ? c.user_b : c.user_a));
  http.get(`${API}/rest/v1/public_profiles?select=id,username,display_name,avatar_url&id=in.(${others.join(',')})`, { headers: h, tags: { name: 'dm_profiles' } });
  const reqs = [];
  convs.forEach((c, i) => {
    reqs.push(['GET', `${API}/rest/v1/dm_messages?select=body,created_at,media_url,voice_url,gift_offer_id&conversation_id=eq.${c.id}&order=created_at.desc&limit=1`, null, { headers: h, tags: { name: 'dm_last' } }]);
    reqs.push(['HEAD', `${API}/rest/v1/dm_messages?select=id&conversation_id=eq.${c.id}&sender_id=eq.${others[i]}&read_at=is.null`, null, { headers: { ...h, Prefer: 'count=exact' }, tags: { name: 'dm_unread' } }]);
  });
  const rs = http.batch(reqs);   // the app fires them with Promise.all
  check(rs, { 'previews 2xx': (a) => a.every((r) => r.status >= 200 && r.status < 300) });
  sleep(2 + Math.random() * 3);
  if (!convs.length) return;
  const c = convs[Math.floor(Math.random() * convs.length)];
  const o = http.get(`${API}/rest/v1/dm_messages?select=*&conversation_id=eq.${c.id}&order=created_at.desc&limit=50`, { headers: h, tags: { name: 'dm_open' } });
  check(o, { 'open 200': (r) => r.status === 200 });
  const s = http.post(`${API}/rest/v1/dm_messages?select=*`, JSON.stringify({ conversation_id: c.id, sender_id: me, body: `lt ${Date.now()}` }), { headers: { ...h, Prefer: 'return=representation' }, tags: { name: 'dm_send' } });
  check(s, { 'send 201': (r) => r.status === 201 });
  http.patch(`${API}/rest/v1/dm_conversations?id=eq.${c.id}`, JSON.stringify({ last_message_at: new Date().toISOString() }), { headers: { ...h, Prefer: 'return=minimal' }, tags: { name: 'dm_bump' } });
  sleep(3 + Math.random() * 5);
}
