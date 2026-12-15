/**
 * JChat 3.0 — the entry sheet with the venue session OPEN (E5): it comes up every time the venue is entered from outside the chat,
 * never on the way back to it. Hermetic (local/hermetic.ts). On the web the outside entry with a live session is the home's
 * "Entrar al chat de {local}" (the link of this visit); a reloaded link starts without a session.
 *
 * Run: cd e2e && npx playwright test -c local.config.ts local/entry-sheet.spec.ts
 */
import { expect, test, type Page } from '@playwright/test';
import { enterChat, openVenue } from './fixtures';
import { type Hermetic } from './hermetic';

test.use({ locale: 'es-MX' });

const sheet = (page: Page) => page.getByTestId('chat-enter');
const chat = (page: Page) => page.getByTestId('chat-more-button');
const gateCalls = (h: Hermetic) => h.rpcCalls.filter((c) => c.name === 'check_geofence_and_join_room').length;

async function leaveTheScreen(page: Page) {
  await page.getByRole('button', { name: /^(Atrás|Volver|Back)$/ }).first().click();
  await expect(page.getByTestId('venue-dock')).toBeVisible({ timeout: 20_000 });
}
/** The home's offer to enter again: an entry from outside. */
async function enterFromOutside(page: Page) {
  await page.getByRole('button', { name: /Entrar al chat de/ }).click();
}

test('"Volver al chat" goes straight in; entering from outside shows the sheet again, once', async ({ page }) => {
  const h = await openVenue(page);
  await enterChat(page);
  await leaveTheScreen(page);

  await page.getByTestId('venue-dock-back').click();
  await expect(chat(page)).toBeVisible({ timeout: 20_000 });
  await expect(sheet(page)).toHaveCount(0);
  await leaveTheScreen(page);

  await enterFromOutside(page);
  await expect(sheet(page)).toBeVisible({ timeout: 20_000 });
  await expect(page).not.toHaveURL(/entryNonce/);

  // Cancel: back home, the session is still open (the card is there) and nothing was asked of the gate.
  const before = gateCalls(h);
  await page.getByTestId('chat-entry-cancel').click();
  await expect(page.getByTestId('venue-dock')).toBeVisible({ timeout: 20_000 });
  expect(gateCalls(h)).toBe(before);
  await page.getByTestId('venue-dock-back').click();
  await expect(chat(page)).toBeVisible({ timeout: 20_000 });
  await expect(sheet(page)).toHaveCount(0);
  await leaveTheScreen(page);

  // Enter from the sheet: no "switch venue" question, straight to the chat, and it does not come back.
  await enterFromOutside(page);
  await enterChat(page);
  await expect(page.getByText(/¿Cambiar a/)).toHaveCount(0);
  await page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));
  await page.setViewportSize({ width: 844, height: 390 });
  await expect(sheet(page)).toHaveCount(0);
  expect(h.forbidden()).toEqual([]);
  expect(h.blocked).toEqual([]);
});
