// openalexAPI page: builds an OpenAlex-style request, shows records or groups.
// Everything goes through the same API that openalexPro uses.
"use strict";

const $ = (id) => document.getElementById(id);
const state = { mode: "classic", page: 1, lastForm: null, groupCols: [], seq: 0, columns: null, sortable: [],
                kinds: {}, groups: [], builderOql: "", switchSeq: 0 };
const GROUP_IDS = ["groupby", "groupby2", "groupby3"];
const SORTS = [
  ["", "Best match, else most cited"],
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
  $("builder").hidden = mode !== "builder";
  $("oql").hidden = mode !== "oql";
  if (mode === "builder") renderBuilder();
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
  return state.mode !== "oql" ? OAQ.groupByValue(GROUP_IDS.map((id) => $(id).value)).split(",").filter(Boolean) : [];
}

// The form's values (see OAQ.buildUrl in query.js)
function form() {
  return {
    mode: state.mode, oql: $("oqltext").value, filter: $("filter").value,
    search: $("search").value, exact: $("exact").checked,
    groupBy: groupCols().join(","),
    groups: state.mode === "builder" ? structuredClone(state.groups) : undefined,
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
  if (f.mode === "builder") { clearTimeout(previewTimer); preview(); }
  $("run").disabled = true;
  try {
    const resp = await fetch(url, { headers: { Accept: "application/json" } });
    const data = OAQ.parseBody(await resp.text(), resp.status);
    if (seq !== state.seq) return;
    if (!resp.ok) return showError(errorText(data, resp.status));
    state.lastForm = f;
    state.lastQuery = data.meta?.x_query || null;
    state.lastCount = OAQ.isGrouped(data) ? null : data.meta?.count ?? null;
    state.groupCols = f.groupBy ? f.groupBy.split(",") : [];
    // the address bar holds the query: reload, bookmark or share it
    history.replaceState(null, "", location.pathname + OAQ.pageLink(f));
    render(data);
    loadFacets(f);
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
  const n = m.count ?? 0;
  $("count").textContent = n.toLocaleString() + (n === 1 ? " work" : " works");
  $("time").textContent = m.db_response_time_ms != null ? `· ${m.db_response_time_ms} ms` : "";
  // an OQO from the builder comes back without OQL: show the builder's preview
  const oql = m.x_query?.oql || (state.mode === "builder" ? state.builderOql : "");
  $("oqlecho").hidden = !oql;
  if (oql) $("oqlecho").querySelector("code").textContent = oql;

  const grouped = OAQ.isGrouped(data);
  $("results").hidden = grouped;
  $("groups").hidden = !grouped;
  const per = m.per_page || Number($("perpage").value);
  const from = (state.page - 1) * per + 1;
  $("range").textContent = !grouped && n ? `(${from.toLocaleString()}–${Math.min(n, from + per - 1).toLocaleString()})` : "";
  if (grouped) renderGroups(data.group_by || [], m); else renderRecords(data.results || [], m);
}

// One entry per work: title, then year · authors · source, then type,
// citations, relevance and DOI
function renderRecords(rows, m) {
  document.querySelector("#results .works").replaceChildren(...rows.map((r) => {
    const short = String(r.id || "").replace(/^.*\//, "");
    const title = el("a", { class: "title", href: "/works/" + encodeURIComponent(short), target: "_blank",
                            rel: "noopener", text: r.display_name || "(no title)" });
    const names = (r.authorships || []).slice(0, 3).map((a) => a.author?.display_name).filter(Boolean);
    const authors = names.length ? names.join(", ") + ((r.authorships || []).length > 3 ? " et al." : "") : null;
    const source = r.primary_location?.source?.display_name;
    const meta = [r.publication_year, authors].filter((x) => x != null && x !== "").map(String);
    const metaLine = el("div", { class: "meta", text: meta.join(" · ") });
    if (source) metaLine.append(meta.length ? " · " : "", el("em", { text: source }));
    const facts = el("div", { class: "facts" },
      r.type ? el("span", { class: "tag", text: r.type }) : null,
      r.cited_by_count != null ? el("span", { text: r.cited_by_count.toLocaleString() + " citations" }) : null,
      r.relevance_score != null ? el("span", { text: "relevance " + r.relevance_score.toFixed(2) }) : null,
      r.doi ? el("a", { href: r.doi, target: "_blank", rel: "noopener", text: r.doi.replace(/^https?:\/\/(dx\.)?doi\.org\//, "doi:") }) : null);
    return el("li", { class: "work" }, title, metaLine.textContent ? metaLine : null, facts);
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
  if (state.mode === "builder") {
    // one group per level, so they combine with AND
    keys.forEach((k, i) => state.groups.push({ join: "and", rows: [
      newRow(state.groupCols[i], "is", OAQ.groupFilterValue(k))] }));
    renderBuilder();
  } else {
    setFilter(OAQ.narrowFilter($("filter").value, state.groupCols, keys));
  }
  GROUP_IDS.forEach((id) => { $(id).value = ""; });
  syncGroupMenus();
  run();
}

// --- switching modes: the query goes along -----------------------------------

// The current query as a body for OpenAlex's /query, or null when it is empty
function queryBody() {
  const f = form();
  if (f.mode === "oql") return f.oql.trim() ? { oql: f.oql.trim() } : null;
  if (f.mode === "builder") {
    const oqo = OAQ.builderOqo(f.groups, f.groupBy);
    return oqo.filter_rows || oqo.group_by ? { oqo } : null;
  }
  const url = OAQ.buildUrl(f);
  return url === "/works" ? null : { oxurl: url };
}

// Switch to another mode and carry the query over, translated by OpenAlex
// (POST /query, free): OQL text, builder groups or classic fields
async function switchMode(mode) {
  if (mode === state.mode) return;
  const body = queryBody();
  setMode(mode);
  $("error").hidden = true;
  if (!body) return;
  const seq = ++state.switchSeq;
  let data;
  try {
    const resp = await fetch("/query", { method: "POST", headers: { "Content-Type": "application/json" },
                                          body: JSON.stringify(body) });
    data = OAQ.parseBody(await resp.text(), resp.status);
  } catch (e) {
    return showError("The query could not be carried over: translation unavailable.");
  }
  if (seq !== state.switchSeq || state.mode !== mode) return;
  if (!data.oqo) return showError("The query was not carried over: " + errorText(data, 400));
  const gb = (data.oqo?.group_by || []).map((g) => g.column_id);
  if (mode === "oql") {
    const oql = data.oql_oneline || data.oql;
    if (oql) $("oqltext").value = oql;
    else showError("This query has no OQL form (" + errorText(data, 400) + ").");
  } else if (mode === "builder") {
    const groups = data.oqo ? OAQ.oqoToBuilder(data.oqo, state.kinds) : null;
    if (groups) {
      state.groups = groups;
      setGroupMenus(gb);
      renderBuilder();
    } else {
      showError("The builder cannot show this query (nested groups, sets of works or missing values); it is unchanged.");
    }
  } else if (data.oxurl) {
    const c = OAQ.parseClassic(data.oxurl);
    setFilter(c.filter);
    $("search").value = c.search;
    $("exact").checked = c.exact;
    setGroupMenus(c.groupBy ? c.groupBy.split(",") : []);
    if ([...$("sort").options].some((o) => o.value === c.sort)) $("sort").value = c.sort;
  } else {
    showError("This query has no classic URL form (e.g. OR across different fields); the filters are unchanged.");
  }
}

function setGroupMenus(cols) {
  GROUP_IDS.forEach((id, i) => {
    const c = cols[i] || "";
    $(id).value = [...$(id).options].some((o) => o.value === c) ? c : "";
  });
  syncGroupMenus();
}

// --- query builder ---------------------------------------------------------

function newRow(field = "", op = "", value = "") {
  return { field, kind: state.kinds[field] || "text", op, value, not: false };
}

// The builder is a list of lines, ANDed: a line is a group of one condition,
// or an "either" group of conditions joined by OR (state.groups)
function addGroup() { renderBuilder(); }

function opLabel(r) {
  const op = OAQ.kindOps(r.kind).find(([v]) => v === r.op) || OAQ.kindOps(r.kind)[0];
  return r.field + (r.not ? " not " : " ") + op[1];
}

// A small menu under `anchor`: items [{label, act}], with a filter box when
// `search`; closes on a pick, Escape or a click elsewhere
function popMenu(anchor, items, search) {
  document.querySelector(".pmenu")?.remove();
  const box = el("div", { class: "pmenu", role: "menu" });
  const list = el("div", { class: "items" });
  const draw = (q = "") => {
    q = q.toLowerCase();
    // exact first, then names (or name parts) starting with it, then the rest
    const rank = (l) => (l === q ? 0 : l.startsWith(q) ? 1 : l.split(/[._ ]/).some((p) => p.startsWith(q)) ? 2 : 3);
    const hits = q
      ? items.filter((it) => !it.sep && it.label.toLowerCase().includes(q))
          .sort((a, b) => rank(a.label.toLowerCase()) - rank(b.label.toLowerCase()))
      : items;
    list.replaceChildren(...hits.map((it) => {
      if (it.sep) return el("hr");
      const b = el("button", { type: "button", role: "menuitem" }, el("span", { text: it.label }),
        it.note ? el("small", { text: it.note }) : null);
      b.addEventListener("click", () => { box.remove(); it.act(); });
      return b;
    }));
  };
  let input = null;
  if (search) {
    input = el("input", { type: "search", placeholder: "field…", "aria-label": "Find a field" });
    input.addEventListener("input", () => draw(input.value));
    input.addEventListener("keydown", (e) => {
      if (e.key === "Enter") { e.preventDefault(); list.querySelector("button")?.click(); }
    });
    box.append(input);
  }
  box.append(list);
  draw();
  const r = anchor.getBoundingClientRect();
  box.style.top = r.bottom + window.scrollY + 4 + "px";
  document.body.append(box);
  // keep it on screen: right-aligned to the anchor when it would overflow
  const left = Math.min(r.left, document.documentElement.clientWidth - box.offsetWidth - 8);
  box.style.left = Math.max(8, left) + window.scrollX + "px";
  (input || list.querySelector("button"))?.focus();
  setTimeout(() => {
    const close = (e) => {
      if (e.type === "keydown" ? e.key === "Escape" : !box.contains(e.target)) {
        box.remove();
        document.removeEventListener("mousedown", close);
        document.removeEventListener("keydown", close);
      }
    };
    document.addEventListener("mousedown", close);
    document.addEventListener("keydown", close);
  });
}

// Field menu: a new condition (into `rows`, or a new line), or an either line
function pickField(anchor, onPick, withEither) {
  const items = Object.keys(state.kinds).sort().map((f) => ({ label: f, act: () => onPick(f) }));
  if (withEither) items.push({ sep: true }, { label: "Either / or …", act: () => onPick(null) });
  popMenu(anchor, items, true);
}

function renderBuilder() {
  const lines = [];
  state.groups.forEach((g, gi) => {
    const n = gi + 1;
    const amp = gi ? "& " : "";
    if (g.join === "or" || g.rows.length > 1) {
      g.join = "or";
      const drop = el("button", { type: "button", class: "x", title: "Remove this line", text: "×" });
      drop.addEventListener("click", () => { state.groups.splice(gi, 1); renderBuilder(); });
      lines.push(el("div", { class: "line" }, el("span", { class: "num", text: n }),
        el("span", { class: "join", text: amp + "either" }), drop));
      g.rows.forEach((r, ri) => lines.push(pillLine(n + "." + (ri + 1), ri ? "or " : "", r, () => {
        g.rows.splice(ri, 1);
        if (!g.rows.length) state.groups.splice(gi, 1);
        renderBuilder();
      }, true)));
      const more = el("button", { type: "button", class: "more", text: "or…" });
      more.addEventListener("click", () => pickField(more, (f) => {
        g.rows.push(newRow(f));
        renderBuilder(true);
      }));
      lines.push(el("div", { class: "line sub" }, el("span", { class: "num", text: n + "." + (g.rows.length + 1) }), more));
    } else {
      lines.push(pillLine(n, amp, g.rows[0], () => { state.groups.splice(gi, 1); renderBuilder(); }));
    }
  });
  const more = el("button", { type: "button", class: "more", text: state.groups.length ? "&…" : "where…" });
  more.addEventListener("click", () => pickField(more, (f) => {
    state.groups.push(f ? { join: "and", rows: [newRow(f)] } : { join: "or", rows: [] });
    renderBuilder(true);
    if (!f) [...document.querySelectorAll("#bgroups .line.sub .more")].pop()?.click(); // its first alternative
  }, true));
  lines.push(el("div", { class: "line" }, el("span", { class: "num", text: state.groups.length + 1 }), more));
  $("bgroups").replaceChildren(...lines);
  if (arguments[0] === true) {
    // focus the value of the condition just added
    const vals = [...$("bgroups").querySelectorAll(".val")];
    vals.find((v) => !v.value)?.focus();
  }
  changed();
}

// One condition: [field op] [value] ×; Enter in the value runs the query
function pillLine(num, prefix, r, onDrop, sub) {
  const pill = el("button", { type: "button", class: "pill", text: opLabel(r), title: "Operator, negation, field" });
  pill.addEventListener("click", () => popMenu(pill, [
    ...OAQ.kindOps(r.kind).map(([v, t]) => ({ label: r.field + " " + t, act: () => { r.op = v; renderBuilder(); } })),
    { sep: true },
    { label: r.not ? "Remove not" : "Negate (not)", act: () => { r.not = !r.not; renderBuilder(); } },
    { label: "Change field…", act: () => pickField(pill, (f) => {
      Object.assign(r, newRow(f, "", r.kind === (state.kinds[f] || "text") ? r.value : ""));
      renderBuilder(true);
    }) },
    { label: "Remove", act: onDrop },
  ]));
  let value;
  if (r.kind === "boolean") {
    value = el("select", { class: "val", "aria-label": "Value" },
      el("option", { value: "true", text: "true" }), el("option", { value: "false", text: "false" }));
    value.value = r.value === "false" ? "false" : "true";
    r.value = value.value;
  } else {
    const type = r.kind === "number" ? "number" : r.kind === "date" ? "date" : "text";
    value = el("input", { type, class: "val", "aria-label": "Value",
      placeholder: { number: "number", date: "", search: "words, \"a phrase\"", id: "ID or DOI" }[r.kind] ?? "value" });
    if (type === "number") value.setAttribute("step", "any");
    value.value = r.value;
    value.size = Math.max(8, String(r.value).length + 1);
  }
  const sync = () => { r.value = value.value; if (value.size) value.size = Math.max(8, value.value.length + 1); changed(); };
  value.addEventListener("input", sync);
  value.addEventListener("change", sync);
  value.addEventListener("keydown", (e) => {
    if (e.key === "Enter") { e.preventDefault(); sync(); $("run").click(); }
  });
  const drop = el("button", { type: "button", class: "x", title: "Remove this condition", text: "×" });
  drop.addEventListener("click", onDrop);
  return el("div", { class: "line" + (sub ? " sub" : "") }, el("span", { class: "num", text: num }),
    prefix ? el("span", { class: "join", text: prefix.trim() }) : null, pill, value, drop);
}

// The OQL of the builder's query, from OpenAlex's free translation (POST
// /query is forwarded); the corpus's own columns have no OQL
let previewTimer = null;
function changed() {
  clearTimeout(previewTimer);
  previewTimer = setTimeout(preview, 400);
}

async function preview() {
  const code = $("bpreview").querySelector("code");
  const oqo = OAQ.builderOqo(state.groups, groupCols().join(","));
  try {
    const resp = await fetch("/query", { method: "POST", headers: { "Content-Type": "application/json" },
                                          body: JSON.stringify({ oqo }) });
    const data = OAQ.parseBody(await resp.text(), resp.status);
    state.builderOql = data.oql_oneline || data.oql || "";
    code.textContent = state.builderOql ||
      "(none: " + (errorText(data, resp.status) || "not translatable") + ")";
  } catch (e) {
    state.builderOql = "";
    code.textContent = "(translation unavailable)";
  }
  // results shown for the builder's query carry its OQL too
  if (state.mode === "builder" && !$("status").hidden) {
    $("oqlecho").hidden = !state.builderOql;
    $("oqlecho").querySelector("code").textContent = state.builderOql;
  }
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
    // the folder's name only: the path is the server's business
    const name = String(c.corpus || "").replace(/[\\/]+$/, "").split(/[\\/]/).pop();
    $("corpus").textContent = `${name} · ${c.works.toLocaleString()} works`;
    document.title = `${name} · openalexAPI`;
    state.filters = c.filters || [];
    state.columns = c.columns || null;
    state.sortable = c.sort || [];
    state.kinds = c.kinds || {};
    state.downloadLimit = c.download_limit ?? Infinity; // null: no limit
    if ((c.fulltext || []).length) {
      $("searchlabel").textContent = "Search (title, abstract and full text)";
      $("search").placeholder = $("search").placeholder.replace("titles and abstracts", "titles, abstracts and full texts");
    }
    for (const id of GROUP_IDS) {
      for (const g of c.group_by || []) $(id).append(el("option", { value: g, text: g }));
    }
    state.groupable = c.group_by || [];
    initFacets();
    syncGroupMenus();
  } catch (e) {
    $("corpus").textContent = "Could not read /corpus: " + e.message;
  }
}

// --- facets ----------------------------------------------------------------

// Facets: the works of the query counted by a few columns (one request with
// `group_bys`), shown on the left; a tick filters on a value, several ticks
// in one facet are alternatives (or). Which facets: localStorage.
const FACET_LABELS = {
  publication_year: "Year", type: "Type", "open_access.is_oa": "Open access",
  "primary_topic.id": "Topic", "authorships.institutions.lineage": "Institution",
  "primary_location.source.id": "Source", language: "Language", "authorships.countries": "Country",
  "authorships.author.id": "Author", "open_access.oa_status": "OA status",
};
const FACETS_DEFAULT = ["publication_year", "open_access.is_oa", "type", "primary_topic.id",
                        "authorships.institutions.lineage", "primary_location.source.id"];
const FACET_SHOW = 5; // items before "More…"
state.names = {}; // filter value -> display name, from the facets
state.facetSeq = 0;
state.facetViews = {}; // column -> "table" | "chart"
state.facetData = {}; // column -> [groups, total, form], to redraw one facet

const isNum = (col) => state.kinds[col] === "number";
const facetView = (col) => state.facetViews[col] || (col === "publication_year" ? "chart" : "table");
const facetLabel = (col) => FACET_LABELS[col] || col;

function initFacets() {
  const read = (k) => { try { return JSON.parse(localStorage.getItem(k)); } catch { return null; } };
  const saved = read("oaapi.facets");
  state.facets = (Array.isArray(saved) ? saved : FACETS_DEFAULT).filter((c) => state.groupable.includes(c));
  state.facetViews = read("oaapi.facetViews") || {};
  drawFacetFrame();
  loadFacets(form()); // all works, until a query runs
}

// Which facets, in which order, and how each is shown: kept by the browser
function storeFacets() {
  try {
    localStorage.setItem("oaapi.facets", JSON.stringify(state.facets));
    localStorage.setItem("oaapi.facetViews", JSON.stringify(state.facetViews));
  } catch { /* private mode */ }
}

function saveFacets() {
  storeFacets();
  drawFacetFrame();
  if (state.lastForm) loadFacets(state.lastForm);
}

// The column's header and the "Edit facets" menu; the facets fill in later
function drawFacetFrame() {
  const aside = $("facets");
  const edit = el("button", { type: "button", class: "link", text: "Edit facets", "aria-haspopup": "menu" });
  edit.addEventListener("click", () => popMenu(edit, [
    ...state.groupable.map((c) => ({
      label: (FACET_LABELS[c] ? FACET_LABELS[c] + " · " : "") + c,
      note: state.facets.includes(c) ? "shown (click to hide)" : null,
      act: () => {
        state.facets = state.facets.includes(c) ? state.facets.filter((x) => x !== c) : [...state.facets, c];
        saveFacets();
      },
    })),
    { sep: true },
    { label: "Default facets", act: () => { state.facets = FACETS_DEFAULT.filter((c) => state.groupable.includes(c)); saveFacets(); } },
  ], true));
  aside.replaceChildren(el("div", { class: "fhead" }, el("strong", { text: "Facets" }), edit),
    el("div", { id: "flist" }, state.facets.length ? null : el("p", { class: "muted fnote", text: "No facets: add some with Edit facets." })));
  aside.hidden = false;
  document.querySelector(".layout").classList.add("withfacets");
}

async function loadFacets(f) {
  if (!state.facets?.length) return;
  const seq = ++state.facetSeq;
  // A facet with ticks is counted without its own filter, so its other
  // values stay there to tick as alternatives; the others in one request
  const on = state.facets.filter((c) => ticked(c, f).length);
  const off = state.facets.filter((c) => !on.includes(c));
  const asks = [...(off.length ? [[f, off]] : []), ...on.map((c) => [withoutFacet(f, c), [c]])];
  let answers;
  try {
    answers = await Promise.all(asks.map(async ([q, cols]) => [q, await facetCounts(q, cols)]));
  } catch (e) {
    if (seq === state.facetSeq) $("flist").replaceChildren(el("p", { class: "muted fnote", text: "Facets unavailable: " + e.message }));
    return;
  }
  if (seq !== state.facetSeq) return;
  const got = {};
  // per facet: its groups, its number of works, the page's query and the
  // query it was counted for (without its own filter when it has ticks)
  for (const [q, data] of answers) {
    for (const g of data.group_bys || []) got[g.group_by_key] = [g.groups || [], data.meta?.count ?? 0, f, q];
  }
  Object.assign(state.facetData, got);
  $("flist").replaceChildren(...state.facets.filter((c) => got[c]).map((c) => facetCard(c, ...got[c])));
}

// One `group_bys` request: the query's works, without its grouping or sort
// (groups sort by count)
async function facetCounts(f, cols) {
  const base = OAQ.buildUrl({ ...f, groupBy: "", sort: "" });
  const url = base + (base.includes("?") ? "&" : "?") + "group_bys=" +
    encodeURIComponent(cols.join(",")) + "&per_page=200";
  const resp = await fetch(url, { headers: { Accept: "application/json" } });
  const data = OAQ.parseBody(await resp.text(), resp.status);
  if (!resp.ok) throw new Error(errorText(data, resp.status));
  return data;
}

// The query without the filters of one facet's column
function withoutFacet(f, col) {
  if (f.mode === "builder") return { ...f, groups: f.groups.filter((g) => !g.rows.every((r) => r.field === col)) };
  return { ...f, filter: OAQ.setFilterTerm(f.filter, col, "") };
}

// The values of a facet the query is filtered on
function ticked(col, f) {
  if (f.mode === "builder") {
    return (f.groups || []).flatMap((g) => g.rows).filter((r) => r.field === col && !r.not).map((r) => String(r.value));
  }
  return f.mode === "classic" ? OAQ.filterValues(f.filter, col) : [];
}

function cardOf(col) { return [...$("flist").children].find((c) => c.dataset.col === col); }

// A facet to position `to` of the list (the others keep their order)
function moveFacet(col, to) {
  const list = state.facets.filter((c) => c !== col);
  list.splice(Math.max(0, Math.min(to, list.length)), 0, col);
  state.facets = list;
  storeFacets();
  for (const c of state.facets) { const card = cardOf(c); if (card) $("flist").append(card); }
  cardOf(col)?.querySelector(".fmenu")?.focus();
}

function redrawFacet(col) {
  const card = cardOf(col);
  if (card && state.facetData[col]) card.replaceWith(facetCard(col, ...state.facetData[col]));
}

// A facet: handle (drag to move), title, ⋮ (table or histogram, move, hide), ×
function facetCard(col, groups, total, f, q) {
  const at = state.facets.indexOf(col);
  const chart = facetView(col) === "chart";
  const menu = el("button", { type: "button", class: "fmenu", title: "Facet options", "aria-haspopup": "menu",
                              "aria-label": "Options for " + facetLabel(col), text: "⋮" });
  menu.addEventListener("click", () => popMenu(menu, [
    { label: chart ? "Show as table" : "Show as histogram", act: () => {
      state.facetViews[col] = chart ? "table" : "chart";
      storeFacets();
      redrawFacet(col);
      cardOf(col)?.querySelector(".fmenu")?.focus();
    } },
    { sep: true },
    { label: "Export", note: "the values and counts, as CSV", act: () => exportFacet(col, groups) },
    { label: "View in API", note: "this facet's request (JSON), in a new tab", act: () => window.open(facetApiUrl(col, q), "_blank", "noopener") },
    { label: "Copy OQL", note: "this facet's query, as OQL", act: () => copyFacetOql(col, q, menu) },
    { sep: true },
    ...(at > 0 ? [{ label: "Move up", act: () => moveFacet(col, at - 1) }] : []),
    ...(at < state.facets.length - 1 ? [{ label: "Move down", act: () => moveFacet(col, at + 1) }] : []),
    { label: "Hide", act: () => { state.facets = state.facets.filter((c) => c !== col); saveFacets(); } },
  ]));
  const x = el("button", { type: "button", class: "x", title: "Hide this facet", "aria-label": "Hide " + facetLabel(col), text: "×" });
  x.addEventListener("click", () => { state.facets = state.facets.filter((c) => c !== col); saveFacets(); });
  const handle = el("span", { class: "handle", title: "Drag to move", "aria-hidden": "true", text: "⠿" });
  const card = el("section", { class: "facet card", "aria-label": facetLabel(col) },
    el("div", { class: "ftitle" }, handle, el("span", { class: "fhd", text: facetLabel(col), title: col }), menu, x));
  card.dataset.col = col;
  dragging(card, handle, col);
  groups = groups.filter((g) => g.key !== "unknown");
  if (!groups.length) {
    card.append(el("p", { class: "muted fnote", text: "No values." }));
    return card;
  }
  for (const g of groups) state.names[OAQ.groupFilterValue(g.key)] = g.key_display_name ?? g.key;
  card.append(!chart ? listFacet(col, groups, total, f) : isNum(col) ? numberChart(col, groups, f) : barChart(col, groups, f));
  return card;
}

// A facet's values as a CSV file (key, name, count), from the counts shown
function exportFacet(col, groups) {
  const csv = OAQ.toCsv([["key", "key_display_name", "count"],
    ...groups.map((g) => [g.key, g.key_display_name ?? g.key, g.count])]);
  const url = URL.createObjectURL(new Blob([csv], { type: "text/csv" }));
  const a = el("a", { href: url, download: col.replace(/[^\w.-]+/g, "_") + ".csv" });
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

// The facet's own request: its query grouped by the column (`group_bys` for
// OQL, which cannot take a group_by from the URL)
function facetApiUrl(col, q) {
  const base = location.origin + OAQ.buildUrl({ ...q, groupBy: q.mode === "oql" ? "" : col, sort: "" });
  return q.mode === "oql" ? base + (base.includes("?") ? "&" : "?") + "group_bys=" + encodeURIComponent(col) : base;
}

// The facet's query as OQL ("... count by <column>"), from OpenAlex's free
// translation; the corpus's own columns have none
async function copyFacetOql(col, q, btn) {
  const translate = async (body) => {
    const resp = await fetch("/query", { method: "POST", headers: { "Content-Type": "application/json" },
                                          body: JSON.stringify(body) });
    return OAQ.parseBody(await resp.text(), resp.status);
  };
  try {
    let body;
    if (q.mode === "builder") body = { oqo: OAQ.builderOqo(q.groups, col) };
    else if (q.mode === "classic") body = { oxurl: OAQ.buildUrl({ ...q, groupBy: col, sort: "" }) };
    else {
      const d = await translate({ oql: q.oql.trim() });
      if (!d.oqo) throw new Error(errorText(d, 400));
      const oqo = { ...d.oqo, group_by: [{ column_id: col }] };
      delete oqo.sort_by;
      body = { oqo };
    }
    const d = await translate(body);
    const oql = d.oql_oneline || d.oql;
    if (!oql) throw new Error(errorText(d, 400));
    await copyText(oql, "OQL", btn, "✓");
  } catch (e) {
    showError("This facet has no OQL form (" + (e.message || "translation unavailable") + ").");
  }
}

// Drag a facet by its handle onto another: it goes above or below that one
function dragging(card, handle, col) {
  handle.addEventListener("mousedown", () => { card.draggable = true; });
  card.addEventListener("dragstart", (e) => {
    state.dragCol = col;
    e.dataTransfer.effectAllowed = "move";
    e.dataTransfer.setData("text/plain", col);
    card.classList.add("dragging");
  });
  const clear = () => card.classList.remove("dropbefore", "dropafter");
  card.addEventListener("dragend", () => {
    card.draggable = false;
    card.classList.remove("dragging");
    state.dragCol = null;
  });
  card.addEventListener("dragover", (e) => {
    if (!state.dragCol || state.dragCol === col) return;
    e.preventDefault();
    const r = card.getBoundingClientRect();
    const after = e.clientY > r.top + r.height / 2;
    card.classList.toggle("dropafter", after);
    card.classList.toggle("dropbefore", !after);
  });
  card.addEventListener("dragleave", clear);
  card.addEventListener("drop", (e) => {
    e.preventDefault();
    const after = card.classList.contains("dropafter");
    clear();
    const from = state.dragCol;
    if (!from || from === col) return;
    const rest = state.facets.filter((c) => c !== from);
    moveFacet(from, rest.indexOf(col) + (after ? 1 : 0));
  });
}

// The first FACET_SHOW items, and "More (n)" for the rest
function withMore(list, items) {
  list.replaceChildren(...items.slice(0, FACET_SHOW));
  if (items.length <= FACET_SHOW) return list;
  const more = el("button", { type: "button", class: "link fmore", text: `More (${items.length})` });
  more.addEventListener("click", () => {
    const open = list.classList.toggle("open");
    list.replaceChildren(...items.slice(0, open ? items.length : FACET_SHOW));
    more.textContent = open ? "Less" : `More (${items.length})`;
  });
  return el("div", {}, list, more);
}

function valueName(col, g) {
  return state.kinds[col] === "boolean" ? (g.key === "true" ? "Yes" : "No") : String(g.key_display_name ?? g.key);
}

// Table: a tick list with counts (numbers in order, highest first)
function listFacet(col, groups, total, f) {
  const on = ticked(col, f).map((v) => v.toLowerCase());
  if (isNum(col)) groups = [...groups].sort((a, b) => Number(b.key) - Number(a.key));
  const max = Math.max(...groups.map((g) => g.count), 1);
  const bool = state.kinds[col] === "boolean";
  const items = groups.map((g) => {
    const v = OAQ.groupFilterValue(g.key);
    const name = valueName(col, g);
    const box = el("input", { type: "checkbox", "aria-label": name });
    box.checked = on.includes(v.toLowerCase());
    box.addEventListener("change", () => tick(col, v));
    const bar = el("span", { class: "fbar" });
    bar.style.width = (100 * g.count / max) + "%";
    const pct = bool && total ? ` (${Math.round(100 * g.count / total)}%)` : "";
    return el("li", {}, el("label", {}, box, el("span", { class: "fname", text: name, title: name })),
      el("span", { class: "fn", text: g.count.toLocaleString() + pct }), bar);
  });
  return withMore(el("ul", { class: "flist" }), items);
}

// Histogram of a text, ID or true/false column: a bar per value, largest
// first; a click on a value ticks it
function barChart(col, groups, f) {
  const on = ticked(col, f).map((v) => v.toLowerCase());
  const max = Math.max(...groups.map((g) => g.count), 1);
  const items = groups.map((g) => {
    const v = OAQ.groupFilterValue(g.key);
    const name = valueName(col, g);
    const sel = on.includes(v.toLowerCase());
    const label = el("button", { type: "button", class: "flabel", title: name, "aria-pressed": String(sel), text: name });
    label.addEventListener("click", () => tick(col, v));
    const bar = el("span", { class: "fb" });
    bar.style.width = (100 * g.count / max) + "%";
    return el("li", { class: sel ? "on" : "" }, label,
      el("span", { class: "ftrack" }, bar, el("span", { class: "fn", text: g.count.toLocaleString() })));
  });
  return withMore(el("ul", { class: "fbars" }), items);
}

// Histogram of a number column (years, counts): bars in order (a click
// filters on the value) and a from–to range
// ponytail: at most 200 values (per_page), the most frequent ones
function numberChart(col, groups, f) {
  const ys = groups.map((g) => ({ y: Number(g.key), n: g.count })).filter((g) => !isNaN(g.y)).sort((a, b) => a.y - b.y);
  if (!ys.length) return el("p", { class: "muted fnote", text: "No values." });
  const max = Math.max(...ys.map((g) => g.n), 1);
  const hist = el("div", { class: "hist", role: "group", "aria-label": facetLabel(col) + ": works per value" }, ...ys.map((g) => {
    const b = el("button", { type: "button", title: `${g.y}: ${g.n.toLocaleString()} works`, "aria-label": `${g.y}: ${g.n} works` });
    b.style.height = Math.max(4, 100 * g.n / max) + "%";
    b.addEventListener("click", () => setRange(col, String(g.y)));
    return b;
  }));
  const cur = f.mode === "classic" ? (OAQ.filterValues(f.filter, col)[0] || "") : "";
  const m = /^(\d+)-(\d+)$/.exec(cur);
  const one = /^\d+$/.test(cur) ? cur : null;
  const lo = ys[0].y;
  const hi = ys[ys.length - 1].y;
  const from = el("input", { type: "number", "aria-label": "From", min: lo, max: hi, value: m ? m[1] : one ?? lo });
  const to = el("input", { type: "number", "aria-label": "To", min: lo, max: hi, value: m ? m[2] : one ?? hi });
  const go = el("button", { type: "button", text: "Apply" });
  go.addEventListener("click", () => setRange(col, from.value === to.value ? from.value : `${from.value}-${to.value}`));
  const range = el("div", { class: "yrange" }, from, el("span", { class: "muted", text: "–" }), to, go);
  if (cur) {
    const clear = el("button", { type: "button", class: "link", text: col === "publication_year" ? "All years" : "All" });
    clear.addEventListener("click", () => setRange(col, ""));
    range.append(clear);
  }
  return el("div", {}, hist, el("div", { class: "hlabels muted" }, el("span", { text: lo }), el("span", { text: hi })), range);
}

// A tick or a range changes the query (in the builder, its lines; in OQL
// mode, the query moves to the builder first) and runs it
async function tick(col, value) { await changeQuery(col, (f) => OAQ.toggleFilterValue(f, col, value), "toggle", value); }
async function setRange(col, v) { await changeQuery(col, (f) => OAQ.setFilterTerm(f, col, v), "set", v); }

async function changeQuery(col, classic, how, value) {
  if (state.mode === "oql") {
    await switchMode("builder");
    if (state.mode !== "builder" || !$("error").hidden) return;
  }
  if (state.mode === "classic") {
    setFilter(classic($("filter").value));
  } else if (how === "set") {
    // a range: one line for a value, two (>=, <=) for a range
    state.groups = state.groups.filter((g) => !g.rows.every((r) => r.field === col));
    const m = /^(\d+)-(\d+)$/.exec(value);
    if (m) {
      state.groups.push({ join: "and", rows: [newRow(col, ">=", m[1])] }, { join: "and", rows: [newRow(col, "<=", m[2])] });
    } else if (value) {
      state.groups.push({ join: "and", rows: [newRow(col, "is", value)] });
    }
    renderBuilder();
  } else {
    // a tick: alternatives of one column share an "either" line
    const g = state.groups.find((x) => x.rows.length && x.rows.every((r) => r.field === col && !r.not));
    const v = String(value).toLowerCase();
    const at = g ? g.rows.findIndex((r) => String(r.value).toLowerCase() === v) : -1;
    if (at >= 0) {
      g.rows.splice(at, 1);
      if (!g.rows.length) state.groups.splice(state.groups.indexOf(g), 1);
      else if (g.rows.length === 1) g.join = "and";
    } else if (g) {
      g.rows.push(newRow(col, "is", value));
      g.join = "or";
    } else {
      state.groups.push({ join: "and", rows: [newRow(col, "is", value)] });
    }
    renderBuilder();
  }
  run();
}

// --- filters as chips ------------------------------------------------------

// The classic filters are the text in #filter; the chips show it, one per
// `column:value`, and × removes one
function setFilter(v) {
  $("filter").value = v;
  renderChips();
}

function renderChips() {
  const terms = OAQ.filterTerms($("filter").value);
  $("fchips").replaceChildren(...terms.map((t, i) => {
    const at = t.indexOf(":");
    const x = el("button", { type: "button", title: "Remove this filter", "aria-label": "Remove " + t, text: "×" });
    x.addEventListener("click", () => {
      terms.splice(i, 1);
      setFilter(terms.join(","));
      if (state.lastForm) run();
    });
    const col = at > 0 ? t.slice(0, at) : "";
    // IDs as the facets named them (an institution's name, not its URL)
    const value = (at > 0 ? t.slice(at + 1) : t).split("|").map((v) => state.names[v] || v).join(" | ");
    return el("span", { class: "chip", title: t },
      col ? el("span", { class: "k", text: FACET_LABELS[col] || col }) : null,
      el("span", { class: "v", text: value }), x);
  }));
}

function showFilterText(show) {
  $("filterbox").hidden = !show;
  $("edittext").setAttribute("aria-expanded", String(show));
  $("edittext").textContent = show ? "Hide filter text" : "Edit filters as text";
}

// + Filter: pick a column, then type its value after `column:`
$("addfilter").addEventListener("click", () => popMenu($("addfilter"), (state.filters || []).map((f) => ({
  label: f, act: () => {
    const v = $("filter").value.trim();
    setFilter((v ? v + "," : "") + f + ":");
    showFilterText(true);
    const box = $("filter");
    box.focus();
    box.setSelectionRange(box.value.length, box.value.length);
  },
})), true));
$("edittext").addEventListener("click", () => showFilterText($("filterbox").hidden));
$("filter").addEventListener("input", renderChips);
// sort and page size change the results shown
for (const id of ["sort", "perpage"]) $(id).addEventListener("change", () => { if (state.lastForm) run(); });

document.querySelectorAll(".modes button").forEach((b) => b.addEventListener("click", () => switchMode(b.dataset.mode)));
$("query").addEventListener("submit", (e) => { e.preventDefault(); run(); });
for (const id of GROUP_IDS) $(id).addEventListener("change", () => { syncGroupMenus(); changed(); });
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
// Share: copy the query as a page link, OQL, API URL or OQO
// Copy to the clipboard; `btn` says so for a moment (`done`, or "<what> copied")
async function copyText(text, what, btn = $("share"), done = what + " copied") {
  const was = btn.textContent;
  try {
    await navigator.clipboard.writeText(text);
    btn.textContent = done;
  } catch {
    prompt(what + ":", text);
  }
  setTimeout(() => { btn.textContent = was; }, 1500);
}

$("share").addEventListener("click", () => {
  if (!state.lastForm) return;
  const f = state.lastForm;
  const oql = state.lastQuery?.oql || (f.mode === "builder" ? state.builderOql : "");
  const oqo = state.lastQuery?.oqo || (f.mode === "builder" ? OAQ.builderOqo(f.groups, f.groupBy) : null);
  const items = [
    { label: "Link", note: "this query on this page (for people)",
      act: () => copyText(location.origin + location.pathname + OAQ.pageLink(f), "Link") },
  ];
  if (oql) items.push({ label: "OQL", note: "structured sentence", act: () => copyText(oql, "OQL") });
  // the query only, without the page's select / per_page / page
  items.push({ label: "API URL", note: "for openalexPro::pro_query() and other clients",
               act: () => copyText(location.origin + OAQ.buildUrl(f), "API URL") });
  if (oqo) items.push({ label: "OQO", note: "JSON object (for agents)", act: () => copyText(JSON.stringify(oqo, null, 2), "OQO") });
  // the works themselves, complete (not for grouped results)
  if (state.lastCount != null) {
    const n = state.lastCount;
    const lim = state.downloadLimit;
    items.push({ sep: true });
    if (lim === 0) {
      items.push({ label: "Parquet file", note: "downloads are turned off on this server", act: () => {} });
    } else if (n > lim) {
      items.push({ label: "Parquet file", note: `${n.toLocaleString()} works: over this server's limit of ${lim.toLocaleString()}; narrow the query`, act: () => {} });
    } else {
      items.push({ label: "Parquet file", note: `download the ${n.toLocaleString()} works, complete`, act: () => {
        const u = OAQ.buildUrl(f);
        const a = el("a", { href: u + (u.includes("?") ? "&" : "?") + "format=parquet", download: "" });
        document.body.append(a);
        a.click();
        a.remove();
      } });
    }
  }
  popMenu($("share"), items);
});

// A page link (?mode=…) fills the form and runs the query
async function openLink() {
  const l = OAQ.readLink(location.search);
  if (!l) return;
  setMode(l.mode);
  if (l.mode === "oql") $("oqltext").value = l.oql;
  else if (l.mode === "builder") {
    state.groups = (l.oqo && OAQ.oqoToBuilder(l.oqo, state.kinds)) || [];
    renderBuilder();
  } else {
    setFilter(l.filter);
    $("search").value = l.search;
    $("exact").checked = l.exact;
  }
  setGroupMenus(l.groupBy ? l.groupBy.split(",") : []);
  if ([...$("sort").options].some((o) => o.value === l.sort)) $("sort").value = l.sort;
  if (l.perPage && [...$("perpage").options].some((o) => Number(o.value) === l.perPage)) {
    $("perpage").value = String(l.perPage);
  }
  run();
}

setSorts(false);
loadCorpus().then(openLink);
