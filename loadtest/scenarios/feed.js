// Flow — FEED: open the feed (following-only, 150 follows per person, ~1,500 candidate posts), scroll one page, like a post, look
// at a profile. LOCAL ONLY. Data: seed-scale.sql. As services/posts.ts + follows: the list of ids is built in the app and sent in the URL.
import http from 'k6/http';
import { check, sleep } from 'k6';
import { API, VUS, flowHeaders, flowIndex, flowOptions, userId } from '../lib/common.js';

export const options = flowOptions(VUS, {
  http_req_failed: ['rate<0.01'],
  'http_req_duration{name:following}': ['p(95)<500'],
  'http_req_duration{name:feed_page}': ['p(95)<500'],
  'http_req_duration{name:profile_counts}': ['p(95)<500'],
});

const SEL = '*,author:users!posts_user_id_fkey(id,username,display_name,avatar_url)';
http.setResponseCallback(http.expectedStatuses({ min: 200, max: 299 }, 409));   // a second like of the same post is a 409
let following = null;

export default function () {
  const h = flowHeaders();
  const me = userId(flowIndex());
  if (!following) {
    const f = http.get(`${API}/rest/v1/follows?select=following_id&follower_id=eq.${me}`, { headers: h, tags: { name: 'following' } });
    check(f, { 'following 200': (r) => r.status === 200 });
    following = f.status === 200 ? f.json().map((x) => x.following_id) : [];
  }
  if (!following.length) { sleep(5); return; }
  const ids = following.join(',');
  for (let page = 0; page < 2; page += 1) {
    const r = http.get(`${API}/rest/v1/posts?select=${SEL}&user_id=in.(${ids})&business_id=is.null&order=created_at.desc&offset=${page * 20}&limit=20`, { headers: h, tags: { name: 'feed_page' } });
    check(r, { 'feed 200': (x) => x.status === 200 });
    if (page === 0 && r.status === 200 && r.json().length) {
      const post = r.json()[Math.floor(Math.random() * r.json().length)];
      const like = http.post(`${API}/rest/v1/post_likes`, JSON.stringify({ post_id: post.id, user_id: me }), { headers: { ...h, Prefer: 'return=minimal,resolution=ignore-duplicates' }, tags: { name: 'like' } });
      check(like, { 'like 2xx/409': (x) => (x.status >= 200 && x.status < 300) || x.status === 409 });
      const pc = http.post(`${API}/rest/v1/rpc/profile_counts`, JSON.stringify({ p_user: post.user_id }), { headers: h, tags: { name: 'profile_counts' } });
      check(pc, { 'counts 200': (x) => x.status === 200 });
    }
    sleep(2 + Math.random() * 3);
  }
  sleep(3 + Math.random() * 4);
}
