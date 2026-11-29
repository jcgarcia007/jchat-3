import type { CSSProperties } from "react";
import Image from "next/image";
import { IconReceipt2 } from "@tabler/icons-react";

/**
 * The brand mark shown next to the product name.
 *
 * - JChat: the app icon image (rounded like an app icon, ≈ 22.5 % of the side). It carries its own
 *   background, so no tile or gradient goes behind it.
 * - Tab POS: the receipt glyph in the tile the page already used (`tabposStyle` is that tile's style),
 *   unchanged.
 *
 * The brand is still picked by CSS (styles/brands/tabpos.css): `.brand-jchat` is hidden and
 * `.brand-tabpos` revealed when `data-brand="tabpos"`. Without `tabposStyle` (pages that only exist for
 * JChat, like the landing) only the JChat image is rendered.
 */
export interface BrandMarkProps {
  /** Side of the JChat icon, in px. */
  size: number;
  /** Size of the receipt glyph in the Tab POS tile. */
  tabposIconSize?: number;
  /** Style of the Tab POS tile (what the page used before for the shared tile). */
  tabposStyle?: CSSProperties;
  /** Class of the Tab POS tile (kept from the old tile). */
  tabposClassName?: string;
}

export default function BrandMark({ size, tabposIconSize, tabposStyle, tabposClassName }: BrandMarkProps) {
  return (
    <>
      <Image
        className="brand-jchat"
        src="/brand/jchat-icon-192.png"
        alt=""
        aria-hidden
        width={size}
        height={size}
        style={{ width: size, height: size, borderRadius: Math.round(size * 0.225), flexShrink: 0 }}
      />
      {tabposStyle ? (
        <span className="brand-tabpos">
          <span className={tabposClassName} style={tabposStyle}>
            <IconReceipt2 size={tabposIconSize ?? Math.round(size * 0.55)} aria-hidden />
          </span>
        </span>
      ) : null}
    </>
  );
}
