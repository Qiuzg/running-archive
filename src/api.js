const BASE = (import.meta.env?.VITE_BASE || "") + "/api";

async function request(path, { allowMissing = false, ...opts } = {}) {
  const url = `${BASE}${path}`;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 15000);
  try {
    const res = await fetch(url, { ...opts, signal: controller.signal });
    if (!res.ok) {
      if (allowMissing && res.status === 404) return null;
      let detail = '';
      try {
        const body = await res.json();
        if (typeof body?.detail === 'string') detail = body.detail;
      } catch (_) {}
      const err = new Error(detail ? `API ${res.status}: ${detail}` : `API ${res.status}: ${url}`);
      err.status = res.status;
      err.detail = detail;
      throw err;
    }
    return res.status === 204 ? null : await res.json();
  } finally { clearTimeout(timer); }
}
async function list(path) {
  const value = await request(path);
  if (!Array.isArray(value)) throw new Error(`Invalid list response: ${path}`);
  return value;
}

export function fetchRoutes(params = {}) {
  const query = new URLSearchParams();
  for (const [key, value] of Object.entries({ preview_points: 0, ...params })) {
    for (const item of Array.isArray(value) ? value : [value]) query.append(key, item);
  }
  const qs = query.toString();
  return list(`/routes${qs ? "?" + qs : ""}`);
}

export function fetchRoutePreview(routeId) {
  return request(`/routes/${encodeURIComponent(routeId)}`, { allowMissing: true });
}

const routeRequests = new Map();
const routeDetails = new Map();
export function fetchRoute(routeId) {
  if (routeDetails.has(routeId)) return Promise.resolve(routeDetails.get(routeId));
  if (!routeRequests.has(routeId)) {
    const pending = request(`/routes/${encodeURIComponent(routeId)}`, { allowMissing: true })
      .then(detail => {
        if (detail) {
          routeDetails.set(routeId, detail);
          if (routeDetails.size > 8) routeDetails.delete(routeDetails.keys().next().value);
        }
        return detail;
      })
      .finally(() => routeRequests.delete(routeId));
    routeRequests.set(routeId, pending);
  }
  return routeRequests.get(routeId);
}

export function fetchRaces(params = {}) {
  const qs = new URLSearchParams(params).toString();
  return list(`/races${qs ? "?" + qs : ""}`);
}

export function fetchRuns(params = {}) {
  const qs = new URLSearchParams(params).toString();
  return list(`/runs${qs ? "?" + qs : ""}`);
}

export function fetchSummary(year) {
  return request(`/stats/summary${year ? "?year=" + year : ""}`);
}

export function fetchYearly(year) {
  return request(`/stats/yearly/${year}`);
}

export function fetchMonthly(year, month) {
  return request(`/stats/monthly/${year}/${month}`);
}

export function fetchYears() {
  return request("/stats/years");
}

export function fetchCities() {
  return list("/cities");
}

export async function fetchDataVersion() {
  const health = await request('/health', { cache: 'no-store' });
  return health.data_version || null;
}
export function clearRouteCache() { routeDetails.clear(); }

function adminHeaders(token, extra = {}) {
  return {
    Authorization: `Bearer ${token}`,
    ...extra,
  };
}

export function verifyAdminToken(token) {
  return request('/admin/verify', {
    headers: adminHeaders(token),
    cache: 'no-store',
  });
}

export function autoClassifyRaces(token) {
  return request('/admin/races/auto-classify', {
    method: 'POST',
    headers: adminHeaders(token),
  });
}

export function updateAdminRace(token, raceId, payload) {
  return request(`/admin/races/${encodeURIComponent(raceId)}`, {
    method: 'PUT',
    headers: adminHeaders(token, { 'Content-Type': 'application/json' }),
    body: JSON.stringify(payload),
  });
}

export function createAdminRace(token, payload) {
  return request('/admin/races', {
    method: 'POST',
    headers: adminHeaders(token, { 'Content-Type': 'application/json' }),
    body: JSON.stringify(payload),
  });
}

export function deleteAdminRace(token, raceId) {
  return request(`/admin/races/${encodeURIComponent(raceId)}`, {
    method: 'DELETE',
    headers: adminHeaders(token),
  });
}

export function promoteRunToRace(token, runId, payload = {}) {
  return request(`/admin/runs/${encodeURIComponent(runId)}/promote`, {
    method: 'POST',
    headers: adminHeaders(token, { 'Content-Type': 'application/json' }),
    body: JSON.stringify(payload),
  });
}

export function demoteRaceToRun(token, raceId) {
  return request(`/admin/races/${encodeURIComponent(raceId)}/demote`, {
    method: 'POST',
    headers: adminHeaders(token),
  });
}
