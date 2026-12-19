// Both the collection and the passport paint their foil in a 300 × 260 frame.
export const RESTING_SPECTRUM = "rotate(8 150 130)"

function offset(position, origin, size) {
  return Math.max(-1, Math.min(1, ((position - origin) / size) * 2 - 1))
}

export function spectrumMotion(pointer, rect) {
  const x = offset(pointer.x, rect.left, rect.width)
  const y = offset(pointer.y, rect.top, rect.height)
  const angle = 8 + x * 8 - y * 3
  const transform = `rotate(${angle} 150 130) translate(${x * 14} ${y * 8})`
  return { x, y, transform }
}
