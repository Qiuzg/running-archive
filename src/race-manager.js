import {
  autoClassifyRaces,
  clearRouteCache,
  createAdminRace,
  deleteAdminRace,
  demoteRaceToRun,
  fetchRaces,
  fetchRoutes,
  fetchRuns,
  promoteRunToRace,
  updateAdminRace,
  verifyAdminToken,
} from "./api.js";
import { escapeHtml } from "./analytics.js";
import { refreshMapData } from "./map.js";
import { renderPanelContent } from "./render/panel-content.js";
import { renderSummary } from "./render/summary.js";
import { rebuildDerivedData, store } from "./state.js";
import { escapeAttr, formatKm } from "./utils.js";
import { SHARE_LAB_PATH } from "./share-lab.js";

export const RACE_MANAGER_PATH = "/manage";
const SESSION_TOKEN_KEY = "running-archive-admin-token";
const LOCAL_TOKEN_KEY = "running-archive-admin-token-persist";

const RACE_TYPE_LABELS = {
  marathon: "全马",
  half_marathon: "半马",
  "10k": "10K",
  other: "其他",
};

let overlay = null;
let verifiedToken = "";
let activeView = "races"; // "races" | "runs"
let editorMode = "idle"; // "idle" | "edit" | "promote" | "create"
let selectedRaceId = null;
let selectedRunId = null;
let runMinKmFilter = 15;
let searchKeyword = "";
let statusMessage = "";
let statusIsError = false;
let busy = false;

export function getSavedAdminToken() {
  if (verifiedToken) return verifiedToken;
  try {
    return (
      sessionStorage.getItem(SESSION_TOKEN_KEY) ||
      localStorage.getItem(LOCAL_TOKEN_KEY) ||
      ""
    );
  } catch {
    return "";
  }
}

export function hasSavedAdminToken() {
  return Boolean(getSavedAdminToken());
}

function saveAdminToken(token, remember = false) {
  verifiedToken = token;
  try {
    sessionStorage.setItem(SESSION_TOKEN_KEY, token);
    if (remember) localStorage.setItem(LOCAL_TOKEN_KEY, token);
    else localStorage.removeItem(LOCAL_TOKEN_KEY);
  } catch {
    // Storage unavailable; keep in-memory token for this tab.
  }
}

function clearAdminToken() {
  verifiedToken = "";
  try {
    sessionStorage.removeItem(SESSION_TOKEN_KEY);
    localStorage.removeItem(LOCAL_TOKEN_KEY);
  } catch {
    // Ignore storage errors.
  }
}

function isManagePath() {
  return window.location.hash.replace(/^#/, "").replace(/\/$/, "") === RACE_MANAGER_PATH;
}

function suggestRaceType(distanceKm) {
  const d = Number(distanceKm || 0);
  if (d >= 40) return "marathon";
  if (d >= 19) return "half_marathon";
  if (d >= 9 && d <= 11.5) return "10k";
  return "other";
}

function suggestRaceName(type, dateStr, city) {
  const label = RACE_TYPE_LABELS[type] || "比赛";
  const place = (city || "").trim();
  return place && place !== "户外" ? `${place}${label} ${dateStr}` : `${label} ${dateStr}`;
}

function setStatus(message, isError = false) {
  statusMessage = message;
  statusIsError = isError;
  const el = overlay?.querySelector("#rmStatus");
  if (!el) return;
  el.textContent = message;
  el.classList.toggle("is-error", isError);
}

async function syncAfterMutation() {
  const [races, routes, runs] = await Promise.all([
    fetchRaces(),
    fetchRoutes(),
    fetchRuns(),
  ]);
  Object.assign(store, { races, routes, runs, routeDetailCache: {} });
  for (const key of ["races", "routes", "runs"]) store.dataStatus[key] = "ready";
  clearRouteCache();
  rebuildDerivedData();
  renderSummary();
  renderPanelContent();
  refreshMapData().catch(() => {});
}

function sortedRaces() {
  const q = searchKeyword.trim().toLowerCase();
  return [...store.races]
    .filter((r) => {
      if (!q) return true;
      return [r.name, r.city, r.date, r.bib_number, r.notes]
        .filter(Boolean)
        .some((v) => String(v).toLowerCase().includes(q));
    })
    .sort((a, b) => String(b.date).localeCompare(String(a.date)));
}

function sortedRuns() {
  const q = searchKeyword.trim().toLowerCase();
  const raceSourceIds = new Set(store.races.map((r) => r.source_run_id).filter(Boolean));
  const raceRouteIds = new Set(store.races.map((r) => r.route_id).filter(Boolean));
  return [...store.runs]
    .filter((r) => !raceSourceIds.has(r.id) && !(r.route_id && raceRouteIds.has(r.route_id)))
    .filter((r) => Number(r.distance_km || 0) >= runMinKmFilter)
    .filter((r) => {
      if (!q) return true;
      return [r.name, r.city, r.date]
        .filter(Boolean)
        .some((v) => String(v).toLowerCase().includes(q));
    })
    .sort((a, b) => String(b.date).localeCompare(String(a.date)));
}

function handleApiError(error, fallback) {
  if (error?.status === 401 || error?.status === 403) {
    clearAdminToken();
    setStatus("同步口令无效或已过期，请重新验证。", true);
    renderOverlayBody();
    return;
  }
  setStatus(error?.detail || error?.message || fallback, true);
}

function renderAuthGate() {
  return `
    <div class="rm-auth">
      <div class="rm-card rm-auth__card">
        <p class="eyebrow">ADMIN ACCESS</p>
        <h2>验证同步口令</h2>
        <p class="rm-muted">使用服务器配置的 <code>RUNNING_SYNC_TOKEN</code> 登录后，可自动归类历史比赛、修改赛事名称或将跑步记录设为比赛。</p>
        <form id="rmAuthForm" class="rm-form">
          <label>
            <span>同步口令</span>
            <input id="rmTokenInput" type="password" autocomplete="current-password" placeholder="输入 RUNNING_SYNC_TOKEN" required />
          </label>
          <label class="rm-checkbox">
            <input id="rmRememberToken" type="checkbox" />
            <span>在此设备记住口令（退出可随时清除）</span>
          </label>
          <button class="share-lab__primary" type="submit" ${busy ? "disabled" : ""}>${busy ? "验证中…" : "验证进入"}</button>
        </form>
        <p class="share-lab__status ${statusIsError ? "is-error" : ""}" id="rmStatus">${escapeHtml(statusMessage)}</p>
      </div>
    </div>`;
}

function renderEditorPanel() {
  if (editorMode === "edit" && selectedRaceId) {
    const race = store.races.find((r) => r.id === selectedRaceId);
    if (!race) {
      editorMode = "idle";
      return renderEditorPanel();
    }
    const canDemote = Boolean(race.source_run_id || String(race.id).startsWith("race-apple-"));
    return `
      <div class="rm-card rm-editor">
        <div class="rm-editor__head">
          <div>
            <p class="eyebrow">EDIT RACE</p>
            <h3>编辑比赛记录</h3>
          </div>
          ${race.is_pb ? '<span class="badge badge--small">PB</span>' : ""}
        </div>
        <form id="rmEditForm" class="rm-form">
          <label><span>比赛名称</span><input name="name" value="${escapeAttr(race.name)}" required /></label>
          <div class="rm-form__row">
            <label>
              <span>赛事类型</span>
              <select name="type">
                ${Object.entries(RACE_TYPE_LABELS)
                  .map(([val, label]) => `<option value="${val}" ${race.type === val ? "selected" : ""}>${label}</option>`)
                  .join("")}
              </select>
            </label>
            <label><span>城市</span><input name="city" value="${escapeAttr(race.city || "")}" placeholder="如：南京、合肥、马鞍山" /></label>
          </div>
          <div class="rm-form__row">
            <label><span>比赛日期</span><input name="date" type="date" value="${escapeAttr(race.date || "")}" required /></label>
            <label><span>号码牌</span><input name="bib_number" value="${escapeAttr(race.bib_number || "")}" placeholder="可选" /></label>
          </div>
          <div class="rm-form__row">
            <label><span>完赛用时</span><input name="finish_time" value="${escapeAttr(race.finish_time || "")}" placeholder="HH:MM:SS" /></label>
            <label><span>平均配速</span><input name="pace" value="${escapeAttr(race.pace || "")}" placeholder="MM:SS" /></label>
          </div>
          <label><span>距离（km）</span><input name="distance_km" type="number" step="0.01" value="${escapeAttr(race.distance_km ?? 0)}" required /></label>
          <label><span>比赛备注</span><textarea name="notes" rows="3" placeholder="记录天气、补给或感受…">${escapeHtml(race.notes || "")}</textarea></label>
          <div class="rm-form__actions">
            <button class="share-lab__primary" type="submit" ${busy ? "disabled" : ""}>保存修改</button>
            ${canDemote ? `<button type="button" id="rmDemoteBtn" ${busy ? "disabled" : ""}>退回为普通训练</button>` : ""}
            <button type="button" class="rm-danger" id="rmDeleteBtn" ${busy ? "disabled" : ""}>删除比赛</button>
          </div>
        </form>
      </div>`;
  }

  if (editorMode === "promote" && selectedRunId) {
    const run = store.runs.find((r) => r.id === selectedRunId);
    if (!run) {
      editorMode = "idle";
      return renderEditorPanel();
    }
    const route = run.route_id ? store.routes.find((rt) => rt.id === run.route_id) : null;
    const city = (run.city || route?.city || "").trim();
    const suggestedType = suggestRaceType(run.distance_km);
    const suggestedName = suggestRaceName(suggestedType, run.date || "", city);
    return `
      <div class="rm-card rm-editor">
        <div class="rm-editor__head">
          <div>
            <p class="eyebrow">PROMOTE RUN</p>
            <h3>将跑步记录设为比赛</h3>
          </div>
        </div>
        <p class="rm-muted">${escapeHtml(run.date)} · ${formatKm(run.distance_km)} · 用时 ${escapeHtml(run.duration || "--")} · 配速 ${escapeHtml(run.pace || "--")}</p>
        <form id="rmPromoteForm" class="rm-form">
          <label><span>比赛名称</span><input name="name" value="${escapeAttr(suggestedName)}" required /></label>
          <div class="rm-form__row">
            <label>
              <span>赛事类型</span>
              <select name="type">
                ${Object.entries(RACE_TYPE_LABELS)
                  .map(([val, label]) => `<option value="${val}" ${suggestedType === val ? "selected" : ""}>${label}</option>`)
                  .join("")}
              </select>
            </label>
            <label><span>城市</span><input name="city" value="${escapeAttr(city)}" placeholder="如：南京、合肥、马鞍山" /></label>
          </div>
          <label><span>号码牌</span><input name="bib_number" value="" placeholder="可选" /></label>
          <label><span>比赛备注</span><textarea name="notes" rows="3" placeholder="记录比赛体验…"></textarea></label>
          <div class="rm-form__actions">
            <button class="share-lab__primary" type="submit" ${busy ? "disabled" : ""}>确认设为比赛</button>
            <button type="button" id="rmCancelEditor">取消</button>
          </div>
        </form>
      </div>`;
  }

  if (editorMode === "create") {
    const today = new Date().toISOString().slice(0, 10);
    return `
      <div class="rm-card rm-editor">
        <div class="rm-editor__head">
          <div>
            <p class="eyebrow">NEW RACE</p>
            <h3>手动补录比赛</h3>
          </div>
        </div>
        <form id="rmCreateForm" class="rm-form">
          <label><span>比赛名称</span><input name="name" placeholder="如：2026南京马拉松" required /></label>
          <div class="rm-form__row">
            <label>
              <span>赛事类型</span>
              <select name="type">
                ${Object.entries(RACE_TYPE_LABELS)
                  .map(([val, label]) => `<option value="${val}">${label}</option>`)
                  .join("")}
              </select>
            </label>
            <label><span>城市</span><input name="city" placeholder="如：南京" /></label>
          </div>
          <div class="rm-form__row">
            <label><span>比赛日期</span><input name="date" type="date" value="${today}" required /></label>
            <label><span>距离（km）</span><input name="distance_km" type="number" step="0.001" value="42.195" required /></label>
          </div>
          <div class="rm-form__row">
            <label><span>完赛用时</span><input name="finish_time" placeholder="HH:MM:SS" required /></label>
            <label><span>平均配速</span><input name="pace" placeholder="MM:SS" /></label>
          </div>
          <label><span>号码牌</span><input name="bib_number" placeholder="可选" /></label>
          <label><span>比赛备注</span><textarea name="notes" rows="3" placeholder="可选"></textarea></label>
          <div class="rm-form__actions">
            <button class="share-lab__primary" type="submit" ${busy ? "disabled" : ""}>添加比赛</button>
            <button type="button" id="rmCancelEditor">取消</button>
          </div>
        </form>
      </div>`;
  }

  return `
    <div class="rm-card rm-editor rm-editor--empty">
      <p class="eyebrow">WORKSPACE</p>
      <h3>选择一条记录开始管理</h3>
      <p class="rm-muted">点击左侧任意比赛可修改名称、城市、号码牌与备注，或退回为普通训练；切换到“未归类跑步”可将 10K、下午开跑或历史训练一键设为比赛。</p>
    </div>`;
}

function renderWorkspace() {
  const races = sortedRaces();
  const runs = sortedRuns();

  const listHtml =
    activeView === "races"
      ? races.length
        ? races
            .map(
              (race) => `
          <button type="button" class="rm-item ${editorMode === "edit" && selectedRaceId === race.id ? "is-active" : ""}" data-edit-race="${escapeAttr(race.id)}">
            <div class="rm-item__top">
              <span>${escapeHtml(race.date)} · ${escapeHtml(RACE_TYPE_LABELS[race.type] || race.type)}</span>
              <div>
                ${race.is_pb ? '<b class="badge badge--small">PB</b>' : ""}
                ${race.customized ? '<span class="rm-tag">已编辑</span>' : ""}
              </div>
            </div>
            <strong>${escapeHtml(race.name)}</strong>
            <small>${formatKm(race.distance_km)} · ${escapeHtml(race.finish_time || "--")}${race.city ? ` · ${escapeHtml(race.city)}` : ""}${race.bib_number ? ` · #${escapeHtml(race.bib_number)}` : ""}</small>
          </button>`
            )
            .join("")
        : '<p class="rm-muted">没有匹配的比赛记录。</p>'
      : runs.length
      ? runs
          .slice(0, 80)
          .map((run) => {
            const route = run.route_id ? store.routes.find((rt) => rt.id === run.route_id) : null;
            const city = run.city || route?.city || "";
            return `
          <button type="button" class="rm-item ${editorMode === "promote" && selectedRunId === run.id ? "is-active" : ""}" data-promote-run="${escapeAttr(run.id)}">
            <div class="rm-item__top">
              <span>${escapeHtml(run.date)} · ${escapeHtml(run.source || "apple")}</span>
              ${run.race_excluded ? '<span class="rm-tag">已排除</span>' : ""}
            </div>
            <strong>${escapeHtml(run.name || "户外跑步")}</strong>
            <small>${formatKm(run.distance_km)} · ${escapeHtml(run.duration || "--")}${city ? ` · ${escapeHtml(city)}` : ""}</small>
          </button>`;
          })
          .join("")
      : '<p class="rm-muted">当前筛选下没有可转正的跑步记录。</p>';

  return `
    <div class="rm-toolbar">
      <div class="rm-toolbar__left">
        <button type="button" class="share-lab__primary" id="rmAutoClassify" ${busy ? "disabled" : ""}>自动识别未归类比赛</button>
        <button type="button" id="rmCreateBtn" ${busy ? "disabled" : ""}>+ 手动补录</button>
      </div>
      <div class="rm-toolbar__right">
        <button type="button" id="rmGoShareLab">分享实验室</button>
        <button type="button" id="rmLogout">退出管理</button>
      </div>
    </div>
    ${statusMessage ? `<p class="share-lab__status rm-banner ${statusIsError ? "is-error" : ""}" id="rmStatus">${escapeHtml(statusMessage)}</p>` : '<p class="share-lab__status rm-banner" id="rmStatus"></p>'}
    <div class="rm-workspace">
      <div class="rm-card rm-list-panel">
        <div class="rm-tabs" role="tablist">
          <button type="button" class="${activeView === "races" ? "is-active" : ""}" data-rm-view="races">比赛记录 (${store.races.length})</button>
          <button type="button" class="${activeView === "runs" ? "is-active" : ""}" data-rm-view="runs">跑步记录转比赛</button>
        </div>
        <div class="rm-filters">
          <input id="rmSearchInput" type="search" value="${escapeAttr(searchKeyword)}" placeholder="搜索名称、城市或日期…" />
          ${
            activeView === "runs"
              ? `<div class="rm-chips">
                  ${[
                    [15, "15km+"],
                    [10, "10km+"],
                    [0, "全部"],
                  ]
                    .map(
                      ([km, label]) =>
                        `<button type="button" class="${runMinKmFilter === km ? "is-active" : ""}" data-run-min="${km}">${label}</button>`
                    )
                    .join("")}
                </div>`
              : ""
          }
        </div>
        <div class="rm-list">${listHtml}</div>
      </div>
      <div class="rm-editor-col">${renderEditorPanel()}</div>
    </div>`;
}

function renderOverlayBody() {
  if (!overlay) return;
  const body = overlay.querySelector("#rmBody");
  if (!body) return;
  body.innerHTML = hasSavedAdminToken() ? renderWorkspace() : renderAuthGate();
  bindBodyEvents();
}

function bindBodyEvents() {
  if (!overlay) return;

  overlay.querySelector("#rmAuthForm")?.addEventListener("submit", async (e) => {
    e.preventDefault();
    const token = overlay.querySelector("#rmTokenInput")?.value.trim() || "";
    const remember = Boolean(overlay.querySelector("#rmRememberToken")?.checked);
    if (!token) return;
    busy = true;
    setStatus("正在验证口令…");
    renderOverlayBody();
    try {
      await verifyAdminToken(token);
      saveAdminToken(token, remember);
      statusMessage = "已进入比赛管理，可点击任意记录修改或自动识别。";
      statusIsError = false;
      renderPanelContent();
    } catch (error) {
      statusMessage = error?.status === 401 || error?.status === 403 ? "口令不正确，请重试。" : error?.message || "验证失败";
      statusIsError = true;
    } finally {
      busy = false;
      renderOverlayBody();
    }
  });

  overlay.querySelector("#rmLogout")?.addEventListener("click", () => {
    clearAdminToken();
    editorMode = "idle";
    selectedRaceId = null;
    selectedRunId = null;
    statusMessage = "已退出管理模式。";
    statusIsError = false;
    renderPanelContent();
    renderOverlayBody();
  });

  overlay.querySelector("#rmGoShareLab")?.addEventListener("click", () => {
    closeRaceManager(false);
    window.location.hash = `#${SHARE_LAB_PATH}`;
  });

  overlay.querySelector("#rmAutoClassify")?.addEventListener("click", async () => {
    busy = true;
    setStatus("正在扫描未归类跑步记录…");
    renderOverlayBody();
    try {
      const res = await autoClassifyRaces(getSavedAdminToken());
      await syncAfterMutation();
      const promotedCount = res?.promoted?.length || 0;
      const updatedCount = (res?.updated_runs || 0) + (res?.updated_routes || 0);
      statusMessage = promotedCount
        ? `已新识别 ${promotedCount} 场比赛，并补全 ${updatedCount} 条城市/名称记录。`
        : updatedCount
        ? `未发现新的待归类比赛，已补全 ${updatedCount} 条城市/名称记录。`
        : "所有符合条件的上午半马/全马均已归类。";
      statusIsError = false;
      if (promotedCount) {
        activeView = "races";
        selectedRaceId = res.promoted[0].id;
        editorMode = "edit";
      }
    } catch (error) {
      handleApiError(error, "自动识别失败");
    } finally {
      busy = false;
      renderOverlayBody();
    }
  });

  overlay.querySelector("#rmCreateBtn")?.addEventListener("click", () => {
    editorMode = "create";
    selectedRaceId = null;
    selectedRunId = null;
    renderOverlayBody();
  });

  overlay.querySelector("#rmCancelEditor")?.addEventListener("click", () => {
    editorMode = "idle";
    selectedRaceId = null;
    selectedRunId = null;
    renderOverlayBody();
  });

  overlay.querySelectorAll("[data-rm-view]").forEach((btn) => {
    btn.addEventListener("click", () => {
      activeView = btn.dataset.rmView;
      renderOverlayBody();
    });
  });

  overlay.querySelector("#rmSearchInput")?.addEventListener("input", (e) => {
    const pos = e.target.selectionStart;
    searchKeyword = e.target.value;
    renderOverlayBody();
    const input = overlay?.querySelector("#rmSearchInput");
    if (input) {
      input.focus();
      if (pos !== null) input.setSelectionRange(pos, pos);
    }
  });

  overlay.querySelectorAll("[data-run-min]").forEach((btn) => {
    btn.addEventListener("click", () => {
      runMinKmFilter = Number(btn.dataset.runMin);
      renderOverlayBody();
    });
  });

  overlay.querySelectorAll("[data-edit-race]").forEach((btn) => {
    btn.addEventListener("click", () => {
      selectedRaceId = btn.dataset.editRace;
      selectedRunId = null;
      editorMode = "edit";
      renderOverlayBody();
    });
  });

  overlay.querySelectorAll("[data-promote-run]").forEach((btn) => {
    btn.addEventListener("click", () => {
      selectedRunId = btn.dataset.promoteRun;
      selectedRaceId = null;
      editorMode = "promote";
      renderOverlayBody();
    });
  });

  overlay.querySelector("#rmEditForm")?.addEventListener("submit", async (e) => {
    e.preventDefault();
    if (!selectedRaceId) return;
    const fd = new FormData(e.target);
    const payload = {
      name: String(fd.get("name") || "").trim(),
      type: String(fd.get("type") || "other"),
      city: String(fd.get("city") || "").trim(),
      date: String(fd.get("date") || ""),
      bib_number: String(fd.get("bib_number") || "").trim(),
      finish_time: String(fd.get("finish_time") || "").trim(),
      pace: String(fd.get("pace") || "").trim(),
      distance_km: Number(fd.get("distance_km") || 0),
      notes: String(fd.get("notes") || "").trim(),
    };
    busy = true;
    renderOverlayBody();
    try {
      await updateAdminRace(getSavedAdminToken(), selectedRaceId, payload);
      await syncAfterMutation();
      statusMessage = `已保存「${payload.name}」，PB 与统计已同步更新。`;
      statusIsError = false;
    } catch (error) {
      handleApiError(error, "保存失败");
    } finally {
      busy = false;
      renderOverlayBody();
    }
  });

  overlay.querySelector("#rmDemoteBtn")?.addEventListener("click", async () => {
    if (!selectedRaceId || !window.confirm("确定将这场比赛退回为普通跑步记录吗？后续自动同步不会再次把它识别为比赛。")) return;
    busy = true;
    renderOverlayBody();
    try {
      await demoteRaceToRun(getSavedAdminToken(), selectedRaceId);
      await syncAfterMutation();
      editorMode = "idle";
      selectedRaceId = null;
      statusMessage = "已退回为普通跑步记录，并重新计算 PB。";
      statusIsError = false;
    } catch (error) {
      handleApiError(error, "退回失败");
    } finally {
      busy = false;
      renderOverlayBody();
    }
  });

  overlay.querySelector("#rmDeleteBtn")?.addEventListener("click", async () => {
    if (!selectedRaceId || !window.confirm("确定删除这条比赛记录吗？此操作不可撤销。")) return;
    busy = true;
    renderOverlayBody();
    try {
      await deleteAdminRace(getSavedAdminToken(), selectedRaceId);
      await syncAfterMutation();
      editorMode = "idle";
      selectedRaceId = null;
      statusMessage = "比赛记录已删除。";
      statusIsError = false;
    } catch (error) {
      handleApiError(error, "删除失败");
    } finally {
      busy = false;
      renderOverlayBody();
    }
  });

  overlay.querySelector("#rmPromoteForm")?.addEventListener("submit", async (e) => {
    e.preventDefault();
    if (!selectedRunId) return;
    const fd = new FormData(e.target);
    const payload = {
      name: String(fd.get("name") || "").trim(),
      type: String(fd.get("type") || "other"),
      city: String(fd.get("city") || "").trim(),
      bib_number: String(fd.get("bib_number") || "").trim(),
      notes: String(fd.get("notes") || "").trim(),
    };
    busy = true;
    renderOverlayBody();
    try {
      const created = await promoteRunToRace(getSavedAdminToken(), selectedRunId, payload);
      await syncAfterMutation();
      activeView = "races";
      selectedRunId = null;
      selectedRaceId = created.id;
      editorMode = "edit";
      statusMessage = `已将「${created.name}」归入比赛记录。`;
      statusIsError = false;
    } catch (error) {
      handleApiError(error, "设为比赛失败");
    } finally {
      busy = false;
      renderOverlayBody();
    }
  });

  overlay.querySelector("#rmCreateForm")?.addEventListener("submit", async (e) => {
    e.preventDefault();
    const fd = new FormData(e.target);
    const payload = {
      name: String(fd.get("name") || "").trim(),
      type: String(fd.get("type") || "marathon"),
      city: String(fd.get("city") || "").trim(),
      date: String(fd.get("date") || ""),
      distance_km: Number(fd.get("distance_km") || 0),
      finish_time: String(fd.get("finish_time") || "").trim(),
      pace: String(fd.get("pace") || "").trim(),
      bib_number: String(fd.get("bib_number") || "").trim(),
      notes: String(fd.get("notes") || "").trim(),
    };
    busy = true;
    renderOverlayBody();
    try {
      const created = await createAdminRace(getSavedAdminToken(), payload);
      await syncAfterMutation();
      activeView = "races";
      selectedRaceId = created.id;
      editorMode = "edit";
      statusMessage = `已添加比赛「${created.name}」。`;
      statusIsError = false;
    } catch (error) {
      handleApiError(error, "添加比赛失败");
    } finally {
      busy = false;
      renderOverlayBody();
    }
  });
}

export function openRaceManager({ raceId = null } = {}) {
  if (raceId) {
    activeView = "races";
    selectedRaceId = raceId;
    selectedRunId = null;
    editorMode = "edit";
  }
  if (!isManagePath()) {
    window.location.hash = `#${RACE_MANAGER_PATH}`;
  }
  if (overlay) {
    renderOverlayBody();
    return;
  }
  overlay = document.createElement("section");
  overlay.className = "share-lab race-manager";
  overlay.setAttribute("aria-label", "比赛记录管理");
  overlay.innerHTML = `
    <header class="share-lab__header">
      <div>
        <p class="eyebrow">Race Manager</p>
        <h1>比赛记录管理</h1>
        <p>自动识别新同步的比赛，在线编辑赛事名称、城市、号码牌与备注。</p>
      </div>
      <button class="share-lab__close" type="button" aria-label="关闭">×</button>
    </header>
    <div id="rmBody" class="rm-container"></div>`;
  document.body.append(overlay);
  overlay.querySelector(".share-lab__close").addEventListener("click", () => closeRaceManager(true));
  renderOverlayBody();
}

export function closeRaceManager(navigateBack = true) {
  overlay?.remove();
  overlay = null;
  if (navigateBack && isManagePath()) {
    window.location.hash = "#/races";
  }
}

export function initRaceManager() {
  const syncFromUrl = () => {
    if (isManagePath()) openRaceManager();
    else if (overlay) closeRaceManager(false);
  };
  window.addEventListener("hashchange", syncFromUrl);
  syncFromUrl();
}
