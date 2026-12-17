// openalexAPI page: builds an OpenAlex-style request, shows records or groups.
// Everything goes through the same API that openalexPro uses.
"use strict";

const $ = (id) => document.getElementById(id);
const state = { mode: "classic", page: 1, lastForm: null, groupCols: [], seq: 0, columns: null, sortable: [] };
const GROUP_IDS = ["groupby", "groupby2", "groupby3"];
const SORTS = [
  ["", "Default (relevance with a search, else most cited)"],
  ["cited_by_count:desc", "Most cited"],
  ["publication_year:desc", "Newest"],
  ["publication_year:asc", "Oldest"],
  ["relevance_score:desc", "Most relevant (needs a search)"],
];
const GROUP_SORTS = [["", "Largest groups first"], ["key:asc", "By key"]];

function el(tag, attrs = {}, ...children) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === "text") e.textContent = v; else e.setAttribute(k, v);
  }
  for (const c of children) if (c != null) e.append(c);
  return e;
}

function setSorts(grouped) {
  const sel = $("sort");
  const keep = sel.value;
  // sorts on a column the corpus lacks (e.g. cited_by_count) are left out
  const sorts = grouped ? GROUP_SORTS : SORTS.filter(([v]) => {
    const col = v.split(":")[0];
    return !v || col === "relevance_score" || !state.columns || state.columns.includes(col);
  });
  if (!grouped) {
    // the corpus's other sortable columns (dates, counts, extra columns), from /corpus
    const have = new Set(sorts.map(([v]) => v.split(":")[0]));
    for (const c of state.sortable) {
      if (have.has(c)) continue;
      sorts.push([c + ":desc", c + " (highest first)"], [c + ":asc", c + " (lowest first)"]);
    }
  }
  sel.replaceChildren(...sorts.map(([v, t]) => el("option", { value: v, text: t })));
  if ([...sel.options].some((o) => o.value === keep)) sel.value = keep;
}

function setMode(mode) {
  state.mode = mode;
  document.querySelectorAll(".modes button").forEach((b) =>
    b.setAttribute("aria-pressed", String(b.dataset.mode === mode)));
  $("classic").hidden = mode !== "classic";
  $("oql").hidden = mode !== "oql";
  // OQL says itself what to count by ("count of works by type")
  syncGroupMenus();
}

// A further Group by menu is open only when the one before is set
function syncGroupMenus() {
  GROUP_IDS.forEach((id, i) => {
    const prev = i === 0 ? "x" : $(GROUP_IDS[i - 1]).value;
    const off = state.mode === "oql" || !prev || (i > 0 && $(GROUP_IDS[i - 1]).disabled);
    $(id).disabled = off;
    if (off && i > 0) $(id).value = "";
  });
  setSorts(groupCols().length > 0);
}

function groupCols() {
  return state.mode === "classic" ? OAQ.groupByValue(GROUP_IDS.map((id) => $(id).value)).split(",").filter(Boolean) : [];
}

// The form's values (see OAQ.buildUrl in query.js)
function form() {
  return {
    mode: state.mode, oql: $("oqltext").value, filter: $("filter").value,
    search: $("search").value, exact: $("exact").checked,
    groupBy: groupCols().join(","),
    sort: $("sort").value, perPage: Number($("perpage").value),
  };
}

async function run(resetPage = true) {
  if (resetPage) state.page = 1;
  $("error").hidden = true;
  const f = form();
  let url;
  try { url = OAQ.buildUrl(f, state.page, state.columns); } catch (e) { return showError(e.message); }
  const seq = ++state.seq; // only the latest request may render
  $("run").disabled = true;
  try {
    const resp = await fetch(url, { headers: { Accept: "application/json" } });
    const data = OAQ.parseBody(await resp.text(), resp.status);
    if (seq !== state.seq) return;
    if (!resp.ok) return showError(errorText(data, resp.status));
    state.lastForm = f;
    state.groupCols = f.groupBy ? f.groupBy.split(",") : [];
    render(data);
  } catch (e) {
    if (seq === state.seq) showError("Request failed: " + e.message);
  } finally {
    if (seq === state.seq) $("run").disabled = false;
  }
}

function errorText(data, status) {
  const errs = data?.validation?.errors;
  if (errs?.length) return errs.map((e) => e.message).join("\n");
  return data?.message || data?.error || "HTTP " + status;
}

function showError(msg) {
  $("error").textContent = msg;
  $("error").hidden = false;
}

function render(data) {
  const m = data.meta || {};
  $("status").hidden = false;
  $("count").textContent = (m.count ?? 0).toLocaleString() + " works";
  $("time").textContent = m.db_response_time_ms != null ? `(${m.db_response_time_ms} ms)` : "";
  const oql = m.x_query?.oql;
  $("oqlecho").hidden = !oql;
  if (oql) $("oqlecho").querySelector("code").textContent = oql;

  const grouped = OAQ.isGrouped(data);
  $("results").hidden = grouped;
  $("groups").hidden = !grouped;
  if (grouped) renderGroups(data.group_by || [], m); else renderRecords(data.results || [], m);
}

function renderRecords(rows, m) {
  const tbody = document.querySelector("#results tbody");
  const rel = rows.some((r) => r.relevance_score != null);
  $("relhead").hidden = !rel;
  tbody.replaceChildren(...rows.map((r) => {
    const short = String(r.id || "").replace(/^.*\//, "");
    const title = el("a", { href: "/works/" + encodeURIComponent(short), target: "_blank", rel: "noopener",
                            text: r.display_name || "(no title)" });
    const names = (r.authorships || []).slice(0, 3).map((a) => a.author?.display_name).filter(Boolean);
    const more = (r.authorships || []).length > 3 ? " et al." : "";
    const cell = el("td", {}, title, names.length ? el("span", { class: "authors", text: names.join(", ") + more }) : null);
    const relCell = el("td", { class: "num", text: r.relevance_score != null ? r.relevance_score.toFixed(2) : "" });
    relCell.hidden = !rel;
    return el("tr", {}, cell,
      el("td", { text: r.publication_year ?? "" }),
      el("td", { text: r.type ?? "" }),
      el("td", { class: "num", text: (r.cited_by_count ?? "").toLocaleString() }),
      relCell);
  }));
  pager("prev", "next", "pageinfo", m);
}

function renderGroups(groups, m) {
  document.querySelector("#groups .bars").replaceChildren(...groupItems(groups, []));
  pager("gprev", "gnext", "gpageinfo", m, groups.length);
}

// One bar per group; with several dimensions, each group's own groups
// (`groups`) are listed under it. `path`: the keys of the groups above.
function groupItems(groups, path) {
  const max = Math.max(...groups.map((g) => g.count), 1);
  return groups.map((g) => {
    const name = g.key_display_name ?? g.key;
    const keys = [...path, g.key];
    // clicking a group narrows the filters to it (and to the groups above it)
    const label = g.key === "unknown" || keys.length > state.groupCols.length
      ? el("span", { class: "label", title: g.key, text: name })
      : el("button", { type: "button", class: "label", title: "Filter on " + keys.join(", "), text: name });
    if (label.tagName === "BUTTON") label.addEventListener("click", () => narrow(keys));
    const bar = el("span", { class: "bar" });
    bar.style.width = (100 * g.count / max) + "%";
    const sub = g.groups?.length ? el("ol", { class: "bars" }, ...groupItems(g.groups, keys)) : null;
    return el("li", {}, label, el("span", { class: "track" }, bar, el("span", { class: "n", text: g.count.toLocaleString() })), sub);
  });
}

function narrow(keys) {
  if (keys.includes("unknown")) return;
  $("filter").value = OAQ.narrowFilter($("filter").value, state.groupCols, keys);
  GROUP_IDS.forEach((id) => { $(id).value = ""; });
  syncGroupMenus();
  run();
}

// Previous / next by page; records know the total, groups only whether a page is full
function pager(prevId, nextId, infoId, m, groupsOnPage) {
  const per = m.per_page || Number($("perpage").value);
  const pages = groupsOnPage == null ? Math.max(1, Math.ceil((m.count || 0) / per)) : null;
  $(prevId).disabled = state.page <= 1;
  $(nextId).disabled = pages != null ? state.page >= pages : groupsOnPage < per;
  $(infoId).textContent = pages != null ? `Page ${state.page} of ${pages}` : `Page ${state.page}`;
}

function step(delta) {
  state.page = Math.max(1, state.page + delta);
  run(false);
}

async function loadCorpus() {
  try {
    const c = await (await fetch("/corpus")).json();
    $("corpus").textContent = `${c.works.toLocaleString()} works · ${c.corpus}`;
    state.columns = c.columns || null;
    state.sortable = c.sort || [];
    if ((c.fulltext || []).length) $("searchlabel").textContent = "Search (title, abstract and full text)";
    $("filters").replaceChildren(...c.filters.map((f) => {
      const b = el("button", { type: "button", text: f });
      b.addEventListener("click", () => {
        const v = $("filter").value.trim();
        $("filter").value = (v ? v + "," : "") + f + ":";
        $("filter").focus();
      });
      return b;
    }));
    for (const id of GROUP_IDS) {
      for (const g of c.group_by || []) $(id).append(el("option", { value: g, text: g }));
    }
    syncGroupMenus();
  } catch (e) {
    $("corpus").textContent = "Could not read /corpus: " + e.message;
  }
}

document.querySelectorAll(".modes button").forEach((b) => b.addEventListener("click", () => setMode(b.dataset.mode)));
$("query").addEventListener("submit", (e) => { e.preventDefault(); run(); });
for (const id of GROUP_IDS) $(id).addEventListener("change", syncGroupMenus);
$("prev").addEventListener("click", () => step(-1));
$("next").addEventListener("click", () => step(1));
$("gprev").addEventListener("click", () => step(-1));
$("gnext").addEventListener("click", () => step(1));
// the OQL OpenAlex translated the query to, into the OQL box to refine it
$("editoql").addEventListener("click", () => {
  $("oqltext").value = $("oqlecho").querySelector("code").textContent;
  setMode("oql");
  $("oqltext").focus();
});
$("copy").addEventListener("click", async () => {
  if (!state.lastForm) return;
  // the query only, without the page's select / per_page / page
  const full = location.origin + OAQ.buildUrl(state.lastForm);
  try { await navigator.clipboard.writeText(full); $("copy").textContent = "Copied"; }
  catch { prompt("API URL:", full); }
  setTimeout(() => { $("copy").textContent = "Copy API URL"; }, 1500);
});

setSorts(false);
loadCorpus();
