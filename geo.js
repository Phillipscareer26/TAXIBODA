// Estimate only. The server (request_ride) recomputes distance and fare and is the source of truth.
export const ROAD_FACTOR = 1.25; // keep in sync with app_settings.road_factor

export function haversineKm(a, b) {
  const R = 6371, rad = (x) => (x * Math.PI) / 180;
  const dLat = rad(b.latitude - a.latitude), dLng = rad(b.longitude - a.longitude);
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(rad(a.latitude)) * Math.cos(rad(b.latitude)) * Math.sin(dLng / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(h));
}

export const roadKm = (a, b) => Math.round(haversineKm(a, b) * ROAD_FACTOR * 100) / 100;

// Mirrors calc_fare(): round up to next 0.5 km, x price/km x surge, min fare
export function estimateFare(f, km) {
  if (!f) return null;
  return Math.max(Number(f.min_fare), (Math.ceil(km * 2) / 2) * Number(f.price_per_km) * Number(f.surge_multiplier));
}

export const ugx = (n) => 'UGX ' + Math.round(Number(n || 0)).toLocaleString('en-US');

// ---- service areas (server is the authority; this is only for instant feedback) ----
export function inArea(areas, pt) {
  const { latitude: lat, longitude: lng } = pt;
  for (const a of areas || []) {
    if (a.kind === 'circle') {
      if (haversineKm(pt, { latitude: a.center_lat, longitude: a.center_lng }) <= Number(a.radius_km)) return a.name;
    } else if (Array.isArray(a.polygon) && a.polygon.length >= 3) {
      let inside = false;
      for (let i = 0, j = a.polygon.length - 1; i < a.polygon.length; j = i++) {
        const [yi, xi] = a.polygon[i], [yj, xj] = a.polygon[j];
        if ((yi > lat) !== (yj > lat) && lng < ((xj - xi) * (lat - yi)) / (yj - yi) + xi) inside = !inside;
      }
      if (inside) return a.name;
    }
  }
  return null;
}

// tiers: [{min_km, pct}] ; highest min_km <= km wins. Mirrors request_ride().
export function discountFor(tiers, km, fare) {
  const t = [...(tiers || [])].filter((x) => Number(x.min_km) <= km).sort((a, b) => b.min_km - a.min_km)[0];
  if (!t) return 0;
  const d = Math.floor((fare * Number(t.pct)) / 100 / 50) * 50;
  return d >= fare ? 0 : d;
}
