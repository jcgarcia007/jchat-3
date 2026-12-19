// Flow — VENUE: a person walks into a venue and stays in its chat. LOCAL ONLY. Data: seed-scale.sql.
//   once: check_geofence_and_join_room (inside the 100 m radius) → first page of messages → who is here (room_people_tables)
//   then, every 4–8 s: a 1-in-6 chance of sending a message (insert + select, as ChatRoomScreen does), and the "who is here" list
//   again with the probability the app asks for it (every 60 s, plus after each presence change: LOADTEST_PEOPLE_EVERY_S, default 10 s
//   per person = a venue where somebody comes or goes every few seconds).
import http from 'k6/http';
import { check, sleep } from 'k6';
import { API, VUS, businessId, flowHeaders, flowIndex, flowOptions, roomId, userId, venueLat, venueLng, venueOf } from '../lib/common.js';

export const options = flowOptions(VUS, {
  http_req_failed: ['rate<0.01'],
  'http_req_duration{name:geofence_join}': ['p(95)<500'],
  'http_req_duration{name:room_messages}': ['p(95)<500'],
  'http_req_duration{name:room_people_tables}': ['p(95)<500'],
  'http_req_duration{name:message_send}': ['p(95)<500'],
});

const PEOPLE_EVERY_S = parseFloat(__ENV.LOADTEST_PEOPLE_EVERY_S || '10');
const COLS = 'id,room_id,user_id,body,type,media_url,metadata,is_system,created_at';
let entered = false;

export default function () {
  const h = { headers: flowHeaders() };
  const me = flowIndex();
  const v = venueOf(me);
  const room = roomId(v);
  if (!entered) {
    const g = http.post(`${API}/rest/v1/rpc/check_geofence_and_join_room`, JSON.stringify({ _room_id: room, _lat: venueLat(v) + 0.0002, _lng: venueLng }), { ...h, tags: { name: 'geofence_join' } });
    check(g, { 'geofence granted': (r) => r.status === 200 && Array.isArray(r.json()) && r.json()[0] && r.json()[0].access_granted === true });
    const m = http.get(`${API}/rest/v1/messages?room_id=eq.${room}&select=${COLS}&order=created_at.desc&limit=50`, { ...h, tags: { name: 'room_messages' } });
    check(m, { 'messages 200': (r) => r.status === 200 });
    const p = http.post(`${API}/rest/v1/rpc/room_people_tables`, JSON.stringify({ p_room: room }), { ...h, tags: { name: 'room_people_tables' } });
    check(p, { 'people 200': (r) => r.status === 200 });
    entered = true;
  }
  const wait = 4 + Math.random() * 4;
  if (Math.random() < 1 / 6) {
    const s = http.post(`${API}/rest/v1/messages?select=${COLS}`, JSON.stringify({ room_id: room, user_id: userId(me), body: `lt ${__VU} ${Date.now()}`, type: 'text', metadata: {}, is_system: false }),
      { headers: { ...h.headers, Prefer: 'return=representation' }, tags: { name: 'message_send' } });
    check(s, { 'send 201': (r) => r.status === 201 });
  }
  if (Math.random() < wait / PEOPLE_EVERY_S) {
    const p = http.post(`${API}/rest/v1/rpc/room_people_tables`, JSON.stringify({ p_room: room }), { ...h, tags: { name: 'room_people_tables' } });
    check(p, { 'people 200': (r) => r.status === 200 });
  }
  sleep(wait);
}
