// The venue's OWNER gets a venue session too (owner: true) so the "Volver al chat" bar shows for them, but WITHOUT geofence:
// no heartbeat, no exit check, no presence, no Match, no like counter, no server calls on leaving.
// Run from mobile/:  node --test scripts/venue-owner-session.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const read = (p) => readFileSync(new URL(`../${p}`, import.meta.url), 'utf8');
const provider = read('context/VenueSessionContext.tsx');
const chat = read('screens/chat/ChatRoomScreen.tsx');

test('the chat starts the venue session for the owner too, marked owner', () => {
  const block = chat.slice(chat.indexOf('const handleEnter = useCallback'), chat.indexOf('// "Not now" / back'));
  assert.doesNotMatch(block, /!isOwner && matchBusinessId/);
  assert.match(block, /if \(matchBusinessId\) \{\s*const started = await venue\.startSession\(/);
  assert.match(block, /owner: isOwner,/);
  // the owner still skips the gate: no location is asked for them (unchanged: useGeofenceGate gets isOwner)
  assert.match(chat, /^\s+isOwner,$/m);
});

test('VenueSession carries owner and startSession stores it', () => {
  assert.match(provider, /owner\?: boolean;/);
  assert.match(provider, /owner: info\.owner === true,\n\s+since: Date\.now\(\),/);
  assert.match(provider, /roomId: info\.roomId, owner: info\.owner === true/);
});

test('no heartbeat, no exit check, no geometry for an owner session', () => {
  assert.match(provider, /const ownerSession = session\?\.owner === true;/);
  assert.match(provider, /if \(!current \|\| current\.owner \|\| AppState\.currentState !== 'active'\) return;/);
  assert.match(provider, /if \(!businessId \|\| ownerSession \|\| !isSupabaseConfigured\) return undefined;/); // geometry fetch
  assert.match(provider, /if \(!businessId \|\| !roomId \|\| ownerSession \|\| !isSupabaseConfigured\) return;\n\s+const timer/); // interval + AppState
  assert.match(provider, /enabled: !!businessId && !!roomId && !ownerSession && isSupabaseConfigured,/); // web resume re-check
});

test('no Match for an owner: never active, no resume call, no like counter', () => {
  assert.match(provider, /matchActiveRef\.current = info\.owner !== true && info\.matchActive === true;/);
  assert.match(provider, /matchActiveRef\.current = active && sessionRef\.current\?\.owner !== true;/);
  assert.match(provider, /if \(info\.owner !== true\) void resumeVenueSessionOnServer\(/);
  assert.match(provider, /if \(!businessId \|\| !userId \|\| ownerSession \|\| !isSupabaseConfigured\) return; \/\/ the owner is not in Match/);
});

test('leaving: the owner ends with reason "user" (no server call) and never "outside"', () => {
  // leaveVenue only calls matchLeaveVenue when matchActiveRef is true, which an owner never is; the server call is only for outside/expelled.
  const leave = provider.slice(provider.indexOf('const leaveVenue = useCallback'), provider.indexOf('// ── Starting'));
  assert.match(leave, /if \(matchActiveRef\.current\) await matchLeaveVenue/);
  assert.match(leave, /endSession\('user'\)/);
  assert.match(provider, /if \(reason === 'outside' \|\| reason === 'expelled'\) \{\s*void endVenueSessionOnServer/);
});

test('the leave confirmation has its own text for the owner (es/en)', () => {
  const src = read('utils/confirmLeaveVenue.ts');
  assert.match(src, /confirmLeaveVenue\(businessName: string, owner = false\)/);
  assert.match(src, /owner \? 'venueSession\.leaveConfirmOwnerBody' : 'venueSession\.leaveConfirmBody'/);
  for (const lang of ['es', 'en']) {
    const j = JSON.parse(read(`i18n/locales/${lang}/chat.json`)).venueSession;
    assert.ok(j.leaveConfirmOwnerBody && j.leaveConfirmOwnerBody !== j.leaveConfirmBody);
  }
  assert.match(read('components/venue/VenueDock.tsx'), /confirmLeaveVenue\(session\.businessName, session\.owner === true\)/);
  assert.match(chat, /confirmLeaveVenue\(business\?\.name \?\? '', isOwner\)/);
});

test('other screens: an owner session offers no gifts and no Match check-in', () => {
  assert.match(read('hooks/useGiftAvailable.ts'), /session && !session\.owner \? session\.businessId : null/);
  assert.match(read('screens/match/MatchMyProfileScreen.tsx'), /const session = venueSession\?\.owner \? null : venueSession;/);
});

test('clients are unchanged: the same startSession call carries owner: false', () => {
  assert.match(provider, /owner: info\.owner === true/); // undefined / false → false
  assert.match(chat, /matchActive: matchAvailable && gamesEnabled,\n\s+owner: isOwner,/);
});
