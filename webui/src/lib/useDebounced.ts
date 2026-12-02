import { useEffect, useState } from 'react'

/**
 * A value that follows `value` after it has been still for `delay` ms.
 *
 * The library's search box is the reason this exists: every keystroke used to be
 * a request, so typing a title fired ten of them and the grid flickered through
 * nine answers nobody asked for. Debouncing the box means one request when the
 * operator stops typing, and the input still updates instantly because it renders
 * its own state, not the debounced one.
 */
export function useDebounced<T>(value: T, delay = 300): T {
  const [settled, setSettled] = useState(value)
  useEffect(() => {
    if (value === settled) return
    const timer = setTimeout(() => setSettled(value), delay)
    return () => clearTimeout(timer)
  }, [value, settled, delay])
  return settled
}
