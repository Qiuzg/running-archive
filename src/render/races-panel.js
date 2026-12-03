import { ensureThumbnails, renderThumbnail, thumbnailFailed } from "../thumbnail-loader.js";
import { escapeHtml } from "../analytics.js";
import { store } from "../state.js";
import { formatKm, formatDate, escapeAttr } from "../utils.js";
import { updateHeroRoute } from "../map.js";
import { resetPanelHeight } from "../ui/panel.js";
import { hasSavedAdminToken, openRaceManager } from "../race-manager.js";

const RACE_TYPES = { marathon: "全马", half_marathon: "半马", "10k": "10K", other: "其他" };

export function renderRacesPanel(container) {
  const allRaces = [...store.races].sort((a, b) => new Date(b.date) - new Date(a.date));
  const visibleRaces = store.panelCollapsed ? allRaces.slice(0, 1) : allRaces;
  const adminMode = hasSavedAdminToken();
  ensureThumbnails();
  const hiddenCount = store.panelCollapsed ? Math.max(0, allRaces.length - 1) : 0;

  if (!visibleRaces.length) {
    container.innerHTML = `
      ${adminMode ? '<button class="panel-load-more" type="button" data-open-race-manager>管理比赛记录</button>' : ""}
      <p class="empty">还没有比赛记录。</p>`;
    container.querySelector('[data-open-race-manager]')?.addEventListener('click', () => openRaceManager());
    return;
  }

  const routeMap = new Map();
  store.routes.forEach(r => routeMap.set(r.id, r));

  container.innerHTML = `
    ${adminMode ? '<button class="panel-load-more" type="button" data-open-race-manager>管理比赛记录</button>' : ""}
    ${thumbnailFailed() ? '<button class="panel-load-more" data-retry-thumbnails>缩略图加载失败，点击重试</button>' : ""}
    <div class="record-grid">${visibleRaces.map((race, index) => renderRaceCard(race, routeMap, index, adminMode)).join("")}</div>
    ${hiddenCount > 0 ? `<p class="panel-collapsed-hint">还有 ${hiddenCount} 场比赛 · 点击 ▲ 展开</p>` : ""}
  `;

  container.querySelector('[data-open-race-manager]')?.addEventListener('click', () => openRaceManager());
  container.querySelector('[data-retry-thumbnails]')?.addEventListener('click', () => ensureThumbnails({ retry: true }));
  bindRaceCardEvents(container);
}

function renderRaceCard(race, routeMap, index, adminMode) {
  const route = race.route_id ? routeMap.get(race.route_id) : null;
  const place = [race.city, race.country].filter(Boolean).join(" · ");
  const hasRoute = race.route_id && route;

  let media;
  if (race.photos?.length) {
    media = `<img src="${escapeAttr(race.photos[0])}" alt="${escapeAttr(race.name)}" />`;
  } else if (route) {
    media = `<div class="race-route-preview">${renderThumbnail(route, index)}</div>`;
  } else {
    media = `<div class="race-card__fallback"><span>${escapeHtml(RACE_TYPES[race.type] || "RUN")}</span><strong>${formatKm(race.distance_km)}</strong></div>`;
  }

  const isActive = hasRoute && race.route_id === store.heroActiveRouteId;
  const subtitle = [place, race.bib_number ? `号码 ${race.bib_number}` : ""].filter(Boolean).join(" · ");
  return `
    <article class="race-card ${isActive ? "is-active" : ""}" ${hasRoute ? `data-route-target="${escapeAttr(race.route_id)}"` : ""}>
      <div class="race-card__media">${media}</div>
      <div class="race-card__body">
        <div class="race-card__meta">
          <span>${escapeHtml(formatDate(race.date))}</span>
          <div class="race-card__meta-actions">
            ${race.is_pb ? '<b class="badge badge--small">PB</b>' : ""}
            ${adminMode ? `<button type="button" class="race-card__edit" data-edit-race-id="${escapeAttr(race.id)}">编辑</button>` : ""}
          </div>
        </div>
        <h3>${escapeHtml(race.name)}</h3>
        ${subtitle ? `<p>${escapeHtml(subtitle)}</p>` : ""}
        <div class="race-card__result">
          <span>${formatKm(race.distance_km)}</span>
          <strong>${escapeHtml(race.finish_time)}</strong>
          <span>${escapeHtml(race.pace)} /km</span>
        </div>
        ${race.notes ? `<p class="race-card__notes">${escapeHtml(race.notes)}</p>` : ""}
      </div>
    </article>`;
}

function bindRaceCardEvents(container) {
  container.querySelectorAll("[data-edit-race-id]").forEach(btn => {
    btn.addEventListener("click", (event) => {
      event.stopPropagation();
      openRaceManager({ raceId: btn.dataset.editRaceId });
    });
  });

  container.querySelectorAll(".race-card[data-route-target]").forEach(card => {
    card.onclick = (event) => {
      if (event.target.closest("button, a, input, select, textarea")) return;
      const routeId = card.dataset.routeTarget;
      if (routeId === store.heroActiveRouteId) return;
      resetPanelHeight();
      updateHeroRoute(routeId, true, "race");
    };
  });
}
