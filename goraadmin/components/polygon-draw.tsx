'use client'
// Draw an area on a Google map by clicking its corners.
//
// Google removed the Maps JavaScript API DrawingManager (version 3.65): the
// Zones and Parking pages used it, and mounting it now throws and takes the
// whole page down. This does the same job with plain map clicks, no extra
// Maps library needed:
//   * each click on the map adds a corner;
//   * clicking the first corner, double-clicking, or pressing Enter closes the
//     area (3 corners or more) → onFinish(path);
//   * Backspace takes the last corner back; Escape → onCancel.
// The page shows its own Undo / Finish / Cancel buttons through the same props.
// While drawing, other shapes on the map should be made non-clickable so a
// click on them lands on the map.
import { useEffect, useRef } from 'react'
// The F (function) versions: the class ones leave a stray copy on the map
// when React mounts them twice (Strict Mode), e.g. a line that outlives the drawing.
import { MarkerF, PolylineF, PolygonF, useGoogleMap } from '@react-google-maps/api'

export type LatLng = { lat: number; lng: number }

/** [points] without corners repeated back to back (a double-click adds one twice). */
export function closePath(points: LatLng[]): LatLng[] {
  const out: LatLng[] = []
  for (const p of points) {
    const last = out[out.length - 1]
    if (last && Math.abs(last.lat - p.lat) < 1e-7 && Math.abs(last.lng - p.lng) < 1e-7) continue
    out.push(p)
  }
  // The first corner clicked again to close: not a corner of its own.
  while (out.length > 3) {
    const a = out[0], z = out[out.length - 1]
    if (Math.abs(a.lat - z.lat) < 1e-7 && Math.abs(a.lng - z.lng) < 1e-7) out.pop(); else break
  }
  return out
}

export function PolygonDraw({ points, onChange, onFinish, onCancel, color = '#16a34a' }: {
  points: LatLng[]
  onChange: (points: LatLng[]) => void
  /** Called with 3 corners or more. */
  onFinish: (path: LatLng[]) => void
  onCancel?: () => void
  color?: string
}) {
  const map = useGoogleMap()
  // The listeners are added once; they read the latest props from here.
  const live = useRef({ points, onChange, onFinish, onCancel })
  live.current = { points, onChange, onFinish, onCancel }

  const finish = () => {
    const path = closePath(live.current.points)
    if (path.length >= 3) live.current.onFinish(path)
  }

  useEffect(() => {
    if (!map) return
    map.setOptions({ draggableCursor: 'crosshair' })
    const click = map.addListener('click', (e: google.maps.MapMouseEvent) => {
      if (!e.latLng) return
      const p = { lat: e.latLng.lat(), lng: e.latLng.lng() }
      const pts = live.current.points, last = pts[pts.length - 1]
      // The second click of a double-click: the same corner, not a new one.
      if (last && Math.abs(last.lat - p.lat) < 1e-7 && Math.abs(last.lng - p.lng) < 1e-7) return
      live.current.onChange([...pts, p])
    })
    // A double-click finishes the area. Caught on the way down to the map
    // (capture) and stopped there: the map's own double-click zoom ignores
    // disableDoubleClickZoom in current Maps versions and jumped the view.
    const div = map.getDiv()
    const dbl = (e: MouseEvent) => { e.stopPropagation(); e.preventDefault(); finish() }
    div.addEventListener('dblclick', dbl, true)
    const key = (e: KeyboardEvent) => {
      const t = e.target as HTMLElement | null
      if (t && (t.tagName === 'INPUT' || t.tagName === 'TEXTAREA' || t.tagName === 'SELECT' || t.isContentEditable)) return
      if (e.key === 'Enter') { e.preventDefault(); finish() }
      else if (e.key === 'Backspace') { e.preventDefault(); live.current.onChange(live.current.points.slice(0, -1)) }
      else if (e.key === 'Escape') live.current.onCancel?.()
    }
    window.addEventListener('keydown', key)
    return () => {
      click.remove()
      div.removeEventListener('dblclick', dbl, true)
      window.removeEventListener('keydown', key)
      map.setOptions({ draggableCursor: null })
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [map])

  const corner = (first: boolean): google.maps.Symbol => ({
    path: google.maps.SymbolPath.CIRCLE,
    scale: first && points.length >= 3 ? 8 : 5,
    fillColor: first ? color : '#ffffff', fillOpacity: 1,
    strokeColor: color, strokeWeight: 2,
  })

  return (
    <>
      {points.length >= 3 && (
        <PolygonF paths={points} options={{ fillColor: color, fillOpacity: 0.15, strokeOpacity: 0, clickable: false, zIndex: 20 }} />
      )}
      {points.length >= 2 && (
        <PolylineF path={points} options={{ strokeColor: color, strokeWeight: 3, clickable: false, zIndex: 21 }} />
      )}
      {points.map((p, i) => (
        <MarkerF key={`${i}:${p.lat}:${p.lng}`} position={p} icon={corner(i === 0)} zIndex={30}
          title={i === 0 ? (points.length >= 3 ? 'Click to close the area' : 'First corner') : `Corner ${i + 1}`}
          clickable={i === 0}
          onClick={i === 0 ? finish : undefined} />
      ))}
    </>
  )
}
