export function visitBounds(map) {
  if (!map?.getBounds) return {}
  const b = map.getBounds()
  const swLng = b.getWest()
  const neLng = b.getEast()

  // When zoomed out far enough to see the whole world — or far enough that
  // getBounds() wraps the antimeridian and returns west >= east — a bbox is
  // meaningless. Sending it builds an inverted ST_MakeEnvelope server-side
  // that matches nothing, so every visit marker vanishes on zoom-out.
  // Drop the bounds entirely; fetchVisits then returns all visits in range.
  if (neLng - swLng >= 360 || swLng >= neLng) return {}

  // Clamp to valid lat/lng so the server envelope stays well-formed.
  return {
    sw_lat: Math.max(b.getSouth(), -90),
    sw_lng: Math.max(swLng, -180),
    ne_lat: Math.min(b.getNorth(), 90),
    ne_lng: Math.min(neLng, 180),
  }
}
