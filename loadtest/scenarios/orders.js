// Flow — MENU + ORDER: read the menu, pay, follow the order; the venue's screen lists the open orders. LOCAL ONLY, NO STRIPE.
//   The Stripe step (payments Edge Function → Stripe → stripe-webhook) is NOT exercised: the order is created the way the webhook
//   creates it, create_paid_order with a LOCAL service_role token and a fake stripe_pi_id. Then my_active_orders (as useActiveOrders
//   asks it), and every 10th VU plays the venue's staff screen (owner_open_orders) every iteration. Think time 8–15 s.
import http from 'k6/http';
import { check, sleep } from 'k6';
import { API, VUS, businessId, flowHeaders, flowIndex, flowOptions, menuItemId, mintToken, ANON_KEY, serviceHeaders, userId, venueOf } from '../lib/common.js';

export const options = flowOptions(VUS, {
  http_req_failed: ['rate<0.01'],
  'http_req_duration{name:menu}': ['p(95)<500'],
  'http_req_duration{name:create_paid_order}': ['p(95)<500'],
  'http_req_duration{name:my_active_orders}': ['p(95)<500'],
});

export default function () {
  const h = flowHeaders();
  const n = flowIndex();
  const v = venueOf(n);
  const biz = businessId(v);
  const menu = http.get(`${API}/rest/v1/menu_items?business_id=eq.${biz}&select=id,name,price_cents,category_id&limit=100`, { headers: h, tags: { name: 'menu' } });
  check(menu, { 'menu 200': (r) => r.status === 200 });
  sleep(3 + Math.random() * 4);
  const items = [{ menu_item_id: menuItemId(v, 1 + (n % 20)), qty: 1, price_cents: 500 }, { menu_item_id: menuItemId(v, 1 + ((n + 7) % 20)), qty: 2, price_cents: 400 }];
  const order = { business_id: biz, user_id: userId(n), status: 'confirmed', order_type: 'counter', subtotal_cents: 1300, total_cents: 1300, source: 'customer_stripe', stripe_pi_id: `pi_lt_${__VU}_${__ITER}_${Date.now()}` };
  const c = http.post(`${API}/rest/v1/rpc/create_paid_order`, JSON.stringify({ p_order: order, p_items: items }), { headers: serviceHeaders(), tags: { name: 'create_paid_order' } });
  check(c, { 'order 200': (r) => r.status === 200 });
  const a = http.post(`${API}/rest/v1/rpc/my_active_orders`, '{}', { headers: h, tags: { name: 'my_active_orders' } });
  check(a, { 'active 200': (r) => r.status === 200 });
  if (__VU % 10 === 0) {
    const owner = { apikey: ANON_KEY, Authorization: `Bearer ${mintToken(`a0000000-0000-4000-8000-${String(v === 1 ? 0 : 10000 - v).padStart(12, '0')}`)}`, 'Content-Type': 'application/json' };
    const s = http.post(`${API}/rest/v1/rpc/owner_open_orders`, JSON.stringify({ p_owner: `a0000000-0000-4000-8000-${String(v === 1 ? 0 : 10000 - v).padStart(12, '0')}` }), { headers: owner, tags: { name: 'owner_open_orders' } });
    check(s, { 'staff list 200': (r) => r.status === 200 });
  }
  sleep(8 + Math.random() * 7);
}
