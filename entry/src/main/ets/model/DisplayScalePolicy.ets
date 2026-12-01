export interface OutputScaleGeometry {
  scale: number;
  boost: number;
  width: number;
  height: number;
}
// Wine font DPI is a separate session policy. Density only converts host vp.
export function resolveOutputScale(percent: number, widthPx: number, heightPx: number,
  density: number): OutputScaleGeometry {
  const scale = Math.max(75, Math.min(150, Number.isFinite(percent) ? percent : 100)) / 100;
  return { scale, boost: scale / Math.max(0.1, density),
    width: Math.max(1, Math.round(widthPx / scale)),
    height: Math.max(1, Math.round(heightPx / scale)) };
}

export const DEFAULT_WINE_DPI: number = 192;
const STANDARD_WINE_DPI: number = 96;
const MAX_WINE_DPI: number = 480;

export function resolveWineDpi(density: number, geometry: OutputScaleGeometry, compactDesktop: boolean): number {
  const hostDpi = Number.isFinite(density) && density > 0
    ? density * STANDARD_WINE_DPI : DEFAULT_WINE_DPI;
  const dpi = hostDpi / geometry.scale;

  // Preserve space for dialogs and browser chrome on mobile fullscreen surfaces.
  let limit = MAX_WINE_DPI;
  if (compactDesktop) {
    const longEdge = Math.max(geometry.width, geometry.height);
    const shortEdge = Math.min(geometry.width, geometry.height);
    limit = Math.min(limit, Math.floor(STANDARD_WINE_DPI * Math.min(longEdge / 1280, shortEdge / 800)));
  }
  return Math.max(STANDARD_WINE_DPI, Math.min(Math.round(dpi), limit));
}
