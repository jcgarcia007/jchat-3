// Flow — REALTIME DMs: what the app's DM listeners cost Realtime. LOCAL ONLY. Data: seed-scale.sql.
// Each VU opens ONE WebSocket with the same subscription the app opens in useDmUnread / ConversationList / useIncomingDmNotice:
// postgres_changes INSERT on public.dm_messages with NO filter (so Realtime has to check every new DM against every subscriber), and
// sends a DM in one of its own conversations every LOADTEST_DM_EVERY_S (default 20 s). Measures: join, the time from the insert to the
// event on the SENDER's own socket (the sender always may see it), and how many events each socket got.
import ws from 'k6/ws';
import http from 'k6/http';
import { check } from 'k6';
import { Counter, Rate, Trend } from 'k6/metrics';
import { ANON_KEY, API, VUS, WS, flowHeaders, flowIndex, flowOptions, flowToken, userId } from '../lib/common.js';

const joinMs = new Trend('realtime_join_ms', true);
const insertToEventMs = new Trend('realtime_insert_to_event_ms', true);
const joined = new Rate('realtime_join_ok');
const delivered = new Rate('realtime_own_event_delivered');
const received = new Counter('realtime_events_received');

export const options = flowOptions(VUS, {
  realtime_join_ok: ['rate>0.99'],
  realtime_insert_to_event_ms: ['p(95)<2000'],
  realtime_own_event_delivered: ['rate>0.99'],
});
const EVERY_MS = 1000 * parseFloat(__ENV.LOADTEST_DM_EVERY_S || '20');
const SESSION_MS = 90000;
let convs = null;

export default function () {
  const h = flowHeaders();
  const me = userId(flowIndex());
  if (!convs) {
    const l = http.get(`${API}/rest/v1/dm_conversations?select=id&or=(user_a.eq.${me},user_b.eq.${me})&limit=10`, { headers: h, tags: { name: 'dm_list' } });
    convs = l.status === 200 ? l.json().map((c) => c.id) : [];
  }
  const topic = `realtime:dm_unread_${me}_${__ITER}`;
  const sentAt = {};
  const started = Date.now();
  let ref = 1;
  ws.connect(`${WS}/realtime/v1/websocket?apikey=${ANON_KEY}&vsn=1.0.0`, null, (socket) => {
    socket.on('open', () => {
      // LOADTEST_DM_FILTER=1: the proposed fix, the same listener filtered to the person's own conversations (conversation_id=in.(…))
      const pc = { event: 'INSERT', schema: 'public', table: 'dm_messages' };
      if (__ENV.LOADTEST_DM_FILTER === '1' && convs.length) pc.filter = `conversation_id=in.(${convs.join(',')})`;
      socket.send(JSON.stringify({ topic, event: 'phx_join', ref: '1', join_ref: '1', payload: { config: { postgres_changes: [pc], private: false }, access_token: flowToken() } }));
      socket.setInterval(() => socket.send(JSON.stringify({ topic: 'phoenix', event: 'heartbeat', payload: {}, ref: String(++ref) })), 25000);
    });
    socket.on('message', (raw) => {
      const m = JSON.parse(raw);
      if (m.event === 'phx_reply' && m.ref === '1') {
        const ok = m.payload && m.payload.status === 'ok';
        joined.add(!!ok);
        if (ok) joinMs.add(Date.now() - started);
      } else if (m.event === 'postgres_changes') {
        received.add(1);
        const rec = m.payload && m.payload.data && m.payload.data.record;
        if (rec && sentAt[rec.body]) { insertToEventMs.add(Date.now() - sentAt[rec.body]); delivered.add(true); delete sentAt[rec.body]; }
      }
    });
    socket.setInterval(() => {
      if (!convs.length) return;
      const body = `ltdm-${__VU}-${Date.now()}`;
      sentAt[body] = Date.now();
      const r = http.post(`${API}/rest/v1/dm_messages`, JSON.stringify({ conversation_id: convs[Math.floor(Math.random() * convs.length)], sender_id: me, body }), { headers: { ...h, Prefer: 'return=minimal' }, tags: { name: 'dm_send' } });
      check(r, { 'dm insert 201': (x) => x.status === 201 });
    }, EVERY_MS + Math.random() * 2000);
    socket.setTimeout(() => {
      // never delivered (an insert younger than 5 s may still be on its way and is not counted)
      for (const b of Object.keys(sentAt)) if (Date.now() - sentAt[b] > 5000) delivered.add(false);
      socket.close();
    }, SESSION_MS);
  });
}
