/**
 * Brings the active category chip to the middle of its horizontal strip.
 *
 * Moves ONLY the strip. `scrollIntoView` also scrolls every ancestor, so calling
 * it from the scroll-spy moved the menu itself while the user was scrolling.
 */
export function centerChip(strip: HTMLElement | null, categoryId: string): void {
  const chip = strip?.querySelector<HTMLElement>(`[data-cat="${categoryId}"]`);
  if (!strip || !chip) return;
  const stripBox = strip.getBoundingClientRect();
  const chipBox = chip.getBoundingClientRect();
  const delta = chipBox.left + chipBox.width / 2 - (stripBox.left + stripBox.width / 2);
  strip.scrollTo({ left: strip.scrollLeft + delta, behavior: "smooth" });
}
