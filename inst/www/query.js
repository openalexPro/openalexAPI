// Pure functions of the openalexAPI page: no DOM, so they can be tested
// (tests/testthat/test-page.R runs them with V8).
"use strict";

var OAQ = (function () {
  var RECORD_FIELDS = ["id", "display_name", "publication_year", "type", "cited_by_count",
                       "authorships", "doi", "primary_location"];

  function encode(params) {
    return Object.keys(params).map(function (k) {
      return encodeURIComponent(k) + "=" + encodeURIComponent(params[k]);
    }).join("&");
  }

  // The API URL (path + query) for a form:
  //   {mode: "classic"|"oql"|"builder", oql, filter, search, exact, groupBy,
  //    sort, perPage, groups (builder rows, see builderOqo)}
  // `page` adds the page's view parameters (per_page, page, select); without
  // it the URL holds only the query, for openalexPro::pro_fetch().
  // `columns` (the corpus's served columns, from /corpus): only these are
  // selected, so a corpus without e.g. cited_by_count still answers.
  function buildUrl(form, page, columns) {
    var p = {};
    var grouped = (form.mode === "classic" || form.mode === "builder") && !!form.groupBy;
    var path;
    if (form.mode === "builder") {
      path = "/";
      p.oqo = JSON.stringify(builderOqo(form.groups, form.groupBy));
    } else if (form.mode === "oql") {
      var oql = (form.oql || "").trim();
      if (!oql) throw new Error("Enter an OQL query.");
      path = "/";
      p.oql = oql;
    } else {
      path = "/works";
      var filter = (form.filter || "").trim().replace(/\s*,\s*/g, ",");
      if (filter) p.filter = filter;
      var search = (form.search || "").trim();
      if (search) p[form.exact ? "search.exact" : "search"] = search;
      if (grouped) p.group_by = form.groupBy;
    }
    if (form.sort) p.sort = form.sort;
    if (page != null) {
      p.per_page = String(form.perPage || 25);
      p.page = String(page);
      if (!grouped) {
        var sel = RECORD_FIELDS.filter(function (f) { return !columns || columns.indexOf(f) >= 0; });
        if (form.mode === "classic" && (form.search || "").trim()) sel.push("relevance_score");
        p.select = sel.join(",");
      }
    }
    var q = encode(p);
    return q ? path + "?" + q : path;
  }

  // The filter value for a group key: slugs of non-native entities without
  // their https://openalex.org/<entity>/ prefix (OpenAlex accepts the other
  // keys, IDs included, as they are)
  function groupFilterValue(key) {
    var slug = /^https:\/\/openalex\.org\/(types|languages|countries|licenses|source-types|sdgs)\//;
    var k = String(key);
    // slug keys are URL-encoded (source-types/ebook%20platform)
    return slug.test(k) ? decodeURIComponent(k.replace(slug, "")) : k;
  }

  // A grouped response has meta.groups_count (a number, also 0) and no results
  function isGrouped(data) {
    return data != null && data.meta != null && data.meta.groups_count != null &&
      data.results === undefined;
  }

  // Parse a response body: JSON, else a message with the status
  function parseBody(text, status) {
    try { return JSON.parse(text); }
    catch (e) { return { message: "HTTP " + status + ": " + String(text).slice(0, 300) }; }
  }

  // The group_by value of the Group by menus: chosen columns in order,
  // each once ("type,publication_year"); OpenAlex takes up to three
  function groupByValue(cols) {
    var out = [];
    (cols || []).forEach(function (c) {
      if (c && out.indexOf(c) < 0) out.push(c);
    });
    return out.join(",");
  }

  // The filter after clicking a group: one `column:value` per level of its
  // path (cols[i] for keys[i]), added to the filters there are
  function narrowFilter(filter, cols, keys) {
    var parts = [];
    var f = (filter || "").trim();
    if (f) parts.push(f);
    keys.forEach(function (k, i) { parts.push(cols[i] + ":" + groupFilterValue(k)); });
    return parts.join(",");
  }

  // The filters of a classic filter string, one `column:value` each (the
  // page shows them as chips; joined with "," again they are the filter)
  function filterTerms(filter) {
    return String(filter || "").split(",").map(function (t) { return t.trim(); })
      .filter(function (t) { return t; });
  }

  // The values of `col` in a filter string: its first term, split at "|"
  function filterValues(filter, col) {
    var terms = filterTerms(filter);
    for (var i = 0; i < terms.length; i++) {
      if (terms[i].indexOf(col + ":") === 0) {
        return terms[i].slice(col.length + 1).split("|").filter(function (v) { return v; });
      }
    }
    return [];
  }

  // The filter with `col` set to `value` (every term of `col` replaced; ""
  // removes them)
  function setFilterTerm(filter, col, value) {
    var terms = filterTerms(filter).filter(function (t) { return t.indexOf(col + ":") !== 0; });
    if (value) terms.push(col + ":" + value);
    return terms.join(",");
  }

  // A facet tick: `value` added to or removed from `col`'s values (or)
  function toggleFilterValue(filter, col, value) {
    var vals = filterValues(filter, col);
    var v = String(value);
    var at = -1;
    vals.forEach(function (x, i) { if (x.toLowerCase() === v.toLowerCase()) at = i; });
    if (at >= 0) vals.splice(at, 1); else vals.push(v);
    return setFilterTerm(filter, col, vals.join("|"));
  }

  // Rows (arrays) as CSV text: fields with a comma, quote or line break are
  // quoted, quotes doubled
  function toCsv(rows) {
    return rows.map(function (r) {
      return r.map(function (v) {
        var t = v == null ? "" : String(v);
        return /[",\r\n]/.test(t) ? '"' + t.replace(/"/g, '""') + '"' : t;
      }).join(",");
    }).join("\r\n") + "\r\n";
  }

  // Operators the builder offers per filter kind (/corpus `kinds`)
  var OPS = {
    number: [["is", "="], [">", ">"], [">=", "≥"], ["<", "<"], ["<=", "≤"]],
    date: [["is", "="], [">", "after"], [">=", "from"], ["<", "before"], ["<=", "until"]],
    boolean: [["is", "is"]],
    search: [["has", "has"]],
    id: [["is", "is"]],
    text: [["is", "is"]],
  };
  function kindOps(kind) { return OPS[kind] || OPS.text; }

  // One builder condition as an OQO leaf, or null when it is incomplete.
  // row: {field, kind, op, value, not}
  function builderLeaf(row) {
    if (!row || !row.field) return null;
    var v = row.value == null ? "" : String(row.value).trim();
    if (v === "") return null;
    var leaf = { column_id: row.field };
    if (row.kind === "boolean") leaf.value = v === "true";
    else if (row.kind === "number" && /^-?\d+(\.\d+)?$/.test(v)) leaf.value = Number(v);
    else leaf.value = v;
    var op = row.op || kindOps(row.kind)[0][0];
    if (row.kind === "search") op = "has";
    if (op !== "is") leaf.operator = op; // an equality leaf has no operator, as OpenAlex writes it
    if (row.not) leaf.is_negated = true;
    return leaf;
  }

  // The OQO of the builder: groups ANDed together, each group's conditions
  // joined with its own `join` ("and" / "or"); `groupBy`: "a,b" or "".
  // groups: [{join, rows: [row, ...]}]
  function builderOqo(groups, groupBy) {
    var rows = [];
    (groups || []).forEach(function (g) {
      var leaves = (g.rows || []).map(builderLeaf).filter(function (x) { return x; });
      if (leaves.length === 1) rows.push(leaves[0]);
      else if (leaves.length > 1) rows.push({ join: g.join === "or" ? "or" : "and", filters: leaves });
    });
    var oqo = { get_rows: "works" };
    if (rows.length) oqo.filter_rows = rows;
    var gb = (groupBy || "").split(",").filter(Boolean);
    if (gb.length) oqo.group_by = gb.map(function (c) { return { column_id: c }; });
    return oqo;
  }

  // Builder lines from an OQO (OpenAlex's translation of the query in another
  // mode), or null when the builder cannot show it: deeper nesting, a negated
  // group, a set of works or a `null` value.
  function oqoToBuilder(oqo, kinds) {
    kinds = kinds || {};
    function row(x) {
      if (!x || x.filters || x.value == null || typeof x.value === "object") return null;
      var kind = kinds[x.column_id] || "text";
      return { field: x.column_id, kind: kind, op: x.operator || (kind === "search" ? "has" : "is"),
               value: String(x.value), not: !!x.is_negated };
    }
    var plain = [];
    var groups = [];
    var rows = (oqo && oqo.filter_rows) || [];
    for (var i = 0; i < rows.length; i++) {
      var x = rows[i];
      if (x.filters) {
        if (x.is_negated) return null;
        var g = { join: x.join === "or" ? "or" : "and", rows: [] };
        for (var j = 0; j < x.filters.length; j++) {
          var r = row(x.filters[j]);
          if (!r) return null;
          g.rows.push(r);
        }
        groups.push(g);
      } else {
        var r1 = row(x);
        if (!r1) return null;
        plain.push(r1);
      }
    }
    // the builder's lines: one per plain condition, AND groups split into lines
    var lines = plain.map(function (r) { return { join: "and", rows: [r] }; });
    groups.forEach(function (g) {
      if (g.join === "or") lines.push(g);
      else g.rows.forEach(function (r) { lines.push({ join: "and", rows: [r] }); });
    });
    return lines;
  }

  // The form fields of a classic URL (OpenAlex's `oxurl`, not encoded)
  function parseClassic(oxurl) {
    var out = { filter: "", search: "", exact: false, groupBy: "", sort: "" };
    var q = String(oxurl || "").split("?").slice(1).join("?");
    q.split("&").forEach(function (part) {
      if (!part) return;
      var i = part.indexOf("=");
      var k = i < 0 ? part : part.slice(0, i);
      var v = i < 0 ? "" : part.slice(i + 1);
      try { v = decodeURIComponent(v.replace(/\+/g, " ")); } catch (e) { /* keep as written */ }
      if (k === "filter") out.filter = v;
      else if (k === "search" || k === "search.exact") { out.search = v; out.exact = k === "search.exact"; }
      else if (k === "group_by") out.groupBy = v;
      else if (k === "sort") out.sort = v;
    });
    return out;
  }

  // The page link of a form ("?mode=…&…"): enough to fill the form again
  // and run the query (readLink). The builder's lines travel as their OQO.
  function pageLink(form) {
    var p = [["mode", form.mode || "classic"]];
    if (form.mode === "oql") p.push(["oql", form.oql || ""]);
    else if (form.mode === "builder") p.push(["oqo", JSON.stringify(builderOqo(form.groups, ""))]);
    else {
      if (form.search) p.push(["search", form.search]);
      if (form.search && form.exact) p.push(["exact", "1"]);
      if (form.filter) p.push(["filter", form.filter]);
    }
    if (form.mode !== "oql" && form.groupBy) p.push(["group_by", form.groupBy]);
    if (form.sort) p.push(["sort", form.sort]);
    if (form.perPage) p.push(["per_page", String(form.perPage)]);
    return "?" + p.map(function (kv) {
      return kv[0] + "=" + encodeURIComponent(kv[1]);
    }).join("&");
  }

  // The form fields of a page link (location.search), or null without `mode`
  function readLink(search) {
    var q = {};
    String(search || "").replace(/^\?/, "").split("&").forEach(function (part) {
      if (!part) return;
      var i = part.indexOf("=");
      var k = i < 0 ? part : part.slice(0, i);
      try { q[k] = decodeURIComponent((i < 0 ? "" : part.slice(i + 1)).replace(/\+/g, " ")); }
      catch (e) { q[k] = ""; }
    });
    if (!q.mode || ["classic", "oql", "builder"].indexOf(q.mode) < 0) return null;
    var oqo = null;
    if (q.mode === "builder" && q.oqo) {
      try { oqo = JSON.parse(q.oqo); } catch (e) { oqo = null; }
    }
    return {
      mode: q.mode, oql: q.oql || "", oqo: oqo, search: q.search || "", exact: q.exact === "1",
      filter: q.filter || "", groupBy: q.group_by || "", sort: q.sort || "",
      perPage: q.per_page ? Number(q.per_page) : null,
    };
  }

  return { buildUrl: buildUrl, kindOps: kindOps, pageLink: pageLink, readLink: readLink, oqoToBuilder: oqoToBuilder, parseClassic: parseClassic, builderLeaf: builderLeaf, builderOqo: builderOqo, groupFilterValue: groupFilterValue, isGrouped: isGrouped,
           parseBody: parseBody, groupByValue: groupByValue, narrowFilter: narrowFilter, filterTerms: filterTerms,
           filterValues: filterValues, setFilterTerm: setFilterTerm, toggleFilterValue: toggleFilterValue, toCsv: toCsv };
})();
