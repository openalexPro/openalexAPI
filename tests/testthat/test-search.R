# Full-text search over title and abstract

has <- function(column, value, is_negated = FALSE) {
  list(
    column_id = column,
    value = value,
    operator = "has",
    is_negated = is_negated
  )
}
# works whose title + abstract match a case-insensitive regex
n_re <- function(con, re) {
  n_sql(
    con,
    paste0(
      "regexp_matches(concat_ws(' ', oaapi_title, oaapi_abstract), ",
      DBI::dbQuoteLiteral(con, paste0("(?i)", re)),
      ")"
    )
  )
}

test_that("exact search: words (AND), phrases in order, wildcards", {
  con <- local_fixture_con()
  ex <- "fulltext.search.exact"
  expect_gt(n_oqo(con, list(has(ex, "deforestation"))), 0)
  expect_equal(
    n_oqo(con, list(has(ex, "deforestation"))),
    n_re(con, "\\bdeforestation\\b")
  )
  expect_equal(
    n_oqo(con, list(has(ex, "tropical deforestation"))),
    n_sql(
      con,
      paste(
        "regexp_matches(concat_ws(' ', oaapi_title, oaapi_abstract), '(?i)\\btropical\\b')",
        "AND regexp_matches(concat_ws(' ', oaapi_title, oaapi_abstract), '(?i)\\bdeforestation\\b')"
      )
    )
  )
  expect_equal(
    n_oqo(con, list(has(ex, '"tropical deforestation"'))),
    n_re(con, "\\btropical\\W+deforestation\\b")
  )
  expect_gt(n_oqo(con, list(has(ex, '"tropical deforestation"'))), 0)
  expect_equal(
    n_oqo(con, list(has(ex, '"deforestation tropical"'))),
    n_re(con, "\\bdeforestation\\W+tropical\\b")
  )
  expect_equal(
    n_oqo(con, list(has(ex, "defor*"))),
    n_re(con, "\\bdefor\\w*\\b")
  )
})

test_that("stemmed search folds word forms; fields narrow the search", {
  con <- local_fixture_con()
  st <- function(v, col = "fulltext.search") n_oqo(con, list(has(col, v)))
  expect_equal(st("forests"), st("forest"))
  expect_gt(
    st("forest"),
    n_oqo(con, list(has("fulltext.search.exact", "forest")))
  )
  expect_equal(st("forest", "title_and_abstract.search"), st("forest"))
  expect_lt(st("forest", "display_name.search"), st("forest"))
  expect_lte(st("forest", "abstract.search"), st("forest"))
  # a word only in a title is found by the title search, not the abstract one
  t <- DBI::dbGetQuery(
    con,
    "SELECT oaapi_title FROM works WHERE oaapi_title ILIKE '%democracy%' LIMIT 1"
  )
  expect_gt(st("democracy", "display_name.search"), 0)
})

test_that("negation and OR combine searches", {
  con <- local_fixture_con()
  f <- has("fulltext.search", "forest")
  t <- has("fulltext.search", "tropical")
  both <- n_oqo(con, list(f, t))
  expect_equal(
    n_oqo(con, list(f, has("fulltext.search", "tropical", TRUE))),
    n_oqo(con, list(f)) - both
  )
  expect_equal(
    n_oqo(con, list(list(join = "or", filters = list(f, t)))),
    n_oqo(con, list(f)) + n_oqo(con, list(t)) - both
  )
})

test_that("relevance: records carry relevance_score, most relevant first", {
  con <- local_fixture_con()
  ctx <- list(
    con = con,
    columns = DBI::dbGetQuery(con, "DESCRIBE works")$column_name,
    served = openalexAPI:::.api_served_columns(con)
  )
  run <- function(oqo, view = list(per_page = 20)) {
    jsonlite::fromJSON(
      openalexAPI:::.api_execute(ctx, oqo, view),
      simplifyVector = FALSE
    )
  }
  r <- run(list(
    get_rows = "works",
    filter_rows = list(has("fulltext.search", "tropical forest"))
  ))
  s <- vapply(r$results, function(x) x$relevance_score, 1)
  expect_gt(length(s), 1)
  expect_false(is.unsorted(rev(s)))
  expect_true(all(s > 0))
  asc <- run(list(
    get_rows = "works",
    filter_rows = list(has("fulltext.search", "forest")),
    sort_by = list(list(column_id = "relevance_score", direction = "asc"))
  ))
  s <- vapply(asc$results, function(x) x$relevance_score, 1)
  expect_false(is.unsorted(s))
  # without a search there is no relevance
  plain <- run(list(get_rows = "works"), list(per_page = 1))
  expect_null(plain$results[[1]]$relevance_score)
  expect_error(
    oqo_to_sql(list(sort_by = list(list(column_id = "relevance_score"))), con),
    "needs a search"
  )
  # search and group_by combine
  g <- run(list(
    get_rows = "works",
    filter_rows = list(has("fulltext.search", "forest")),
    group_by = list(list(column_id = "type"))
  ))
  expect_equal(
    sum(vapply(g$group_by, function(x) x$count, 1)),
    n_oqo(con, list(has("fulltext.search", "forest")))
  )
})

test_that("unsupported search input is a 400", {
  con <- local_fixture_con()
  err <- function(rows) {
    tryCatch(n_oqo(con, rows), oaapi_error = function(e) conditionMessage(e))
  }
  expect_match(err(list(has("fulltext.search", "defor*"))), "exact")
  expect_match(err(list(has("fulltext.search", '"open'))), "quote")
  expect_match(err(list(has("fulltext.search", "  "))), "needs search terms")
  expect_match(
    err(list(has("no_such_field.search", "zurich"))),
    "not supported"
  )
  expect_match(
    err(list(list(column_id = "fulltext.search", value = "x", operator = ">"))),
    "Operator"
  )
})

test_that("a deep tree of many search terms runs in reasonable time", {
  # systematic-review strategies have 100+ terms in nested AND/OR groups; a
  # per-work BM25 call per term did not finish in minutes
  con <- local_fixture_con()
  words <- c(
    "forest",
    "climate",
    "carbon",
    "water",
    "policy",
    "land",
    "species",
    "tropical",
    "energy",
    "health",
    "soil",
    "river",
    "urban",
    "fire",
    "ocean",
    "coral",
    "biodiversity",
    "emission",
    "agriculture",
    "conservation"
  )
  group <- function(ws) {
    list(
      join = "or",
      filters = lapply(ws, function(w) has("fulltext.search", w))
    )
  }
  tree <- list(list(
    join = "and",
    filters = list(
      group(words),
      group(rev(words)),
      list(
        join = "or",
        filters = list(
          group(words[1:10]),
          group(words[11:20]),
          has("fulltext.search", '"tropical forest"')
        )
      )
    )
  ))
  t <- system.time(n <- n_oqo(con, tree))[["elapsed"]]
  expect_lt(t, 60)
  expect_equal(n, n_oqo(con, list(group(words))))
})

test_that("a wildcard-only search can be sorted by relevance", {
  con <- local_fixture_con()
  ctx <- list(
    con = con,
    columns = DBI::dbGetQuery(con, "DESCRIBE works")$column_name,
    served = openalexAPI:::.api_served_columns(con)
  )
  r <- jsonlite::fromJSON(
    openalexAPI:::.api_execute(
      ctx,
      list(
        get_rows = "works",
        filter_rows = list(has("fulltext.search.exact", "defor*"))
      ),
      list(per_page = 2)
    ),
    simplifyVector = FALSE
  )
  expect_gt(r$meta$count, 0)
  expect_equal(r$results[[1]]$relevance_score, 0)
})

test_that("proximity: terms within N words, any order or (classic) in order", {
  con <- local_fixture_con()
  ex <- "fulltext.search.exact"
  gap <- "\\W+(?:\\w+\\W+){0,3}"
  any_order <- n_re(
    con,
    paste0(
      "\\b(?:tropical",
      gap,
      "deforestation|deforestation",
      gap,
      "tropical)\\b"
    )
  )
  expect_gt(any_order, 0)
  expect_equal(
    n_oqo(con, list(has(ex, '"tropical"~3~"deforestation"'))),
    any_order
  )
  expect_equal(
    n_oqo(con, list(has(ex, '"deforestation"~3~"tropical"'))),
    any_order
  )
  in_order <- n_re(con, paste0("\\btropical", gap, "deforestation\\b"))
  expect_equal(
    n_oqo(con, list(has(ex, '"tropical deforestation"~3'))),
    in_order
  )
  expect_lte(in_order, any_order)
  # wildcards inside proximity need the exact search; a stemmed one is refused
  expect_gt(n_oqo(con, list(has(ex, '"tropical"~3~"defor*"'))), 0)
  expect_error(
    n_oqo(con, list(has("fulltext.search", '"tropical"~3~"defor*"'))),
    "exact"
  )
  # within one affiliation string
  aff <- "flatten(list_transform(authorships, lambda a: a.raw_affiliation_strings))"
  one <- n_sql(
    con,
    sprintf(
      paste0(
        "coalesce(list_bool_or(list_transform(%s, lambda s: regexp_matches(s, ",
        "'(?i)\\b(?:columbia\\W+(?:\\w+\\W+){0,2}university|university\\W+(?:\\w+\\W+){0,2}columbia)\\b'))), false)"
      ),
      aff
    )
  )
  expect_gt(one, 0)
  expect_equal(
    n_oqo(
      con,
      list(has(
        "raw_affiliation_strings.search.exact",
        '"columbia"~2~"university"'
      ))
    ),
    one
  )
})

test_that("proximity: chains with a distance per pair; distances are capped", {
  con <- local_fixture_con()
  p <- openalexAPI:::.api_search_parse(
    '"a"~3~"b"~2~"c" "x"~4~"y"~"z"',
    "f",
    TRUE
  )$prox
  expect_equal(p[[1]]$terms, c("a", "b", "c"))
  expect_equal(p[[1]]$n, c(3L, 2L))
  expect_equal(p[[2]]$n, c(4L, 4L)) # a pair without a number takes the previous one
  ex <- "fulltext.search.exact"
  pair <- function(a, b, n) {
    g <- sprintf("\\W+(?:\\w+\\W+){0,%d}", n)
    sprintf(
      "regexp_matches(concat_ws(' ', oaapi_title, oaapi_abstract), '(?i)\\b(?:%s%s%s|%s%s%s)\\b')",
      a,
      g,
      b,
      b,
      g,
      a
    )
  }
  want <- n_sql(
    con,
    paste(
      pair("tropical", "deforestation", 3),
      "AND",
      pair("deforestation", "climate", 6)
    )
  )
  expect_equal(
    n_oqo(con, list(has(ex, '"tropical"~3~"deforestation"~6~"climate"'))),
    want
  )
  expect_error(n_oqo(con, list(has(ex, '"a"~5000~"b"'))), "0 to 1000")
})

test_that("stemmed phrases and proximity match word stems", {
  con <- local_fixture_con()
  st <- "fulltext.search"
  plural <- n_oqo(con, list(has(st, '"tropical forests"')))
  singular <- n_oqo(con, list(has(st, '"tropical forest"')))
  expect_equal(plural, singular)
  expect_gt(
    plural,
    n_oqo(con, list(has("fulltext.search.exact", '"tropical forests"')))
  )
  expect_equal(
    n_oqo(con, list(has(st, '"forests"~3~"tropical"'))),
    n_oqo(con, list(has(st, '"forest"~3~"tropical"')))
  )
  # works on a plain connection too (stem() needs the fts extension)
  plain <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(plain, shutdown = TRUE), add = TRUE)
  s <- oqo_to_sql(
    list(get_rows = "works", filter_rows = list(has(st, '"tropical forests"'))),
    plain
  )
  expect_match(s$where, "tropic")
})

test_that("`<prefix>_fulltext` columns are searched by fulltext.search", {
  dir <- withr::local_tempdir()
  con0 <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con0, shutdown = TRUE), add = TRUE)
  # two works get a full text with a word that is in no title or abstract
  DBI::dbExecute(
    con0,
    sprintf(
      "COPY (SELECT *, CASE WHEN row_number() OVER (ORDER BY id) <= 2
         THEN 'the quokkas were counted in the field' END AS policy_fulltext,
         'not text' AS policy_fulltext_note
       FROM read_parquet('%s/*/*.parquet', union_by_name = true))
       TO '%s/w.parquet' (FORMAT parquet)",
      fixture("corpus_jq"),
      dir
    )
  )
  con <- openalexAPI:::.api_open(prepare_corpus(
    dir,
    cache_dir = withr::local_tempdir(),
    verbose = FALSE
  ))
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  s <- function(column, value) {
    list(leaf(column, value, "has"))
  }
  expect_equal(
    n_sql(
      con,
      "oaapi_abstract ILIKE '%quokka%' OR oaapi_title ILIKE '%quokka%'"
    ),
    0
  )
  expect_equal(n_oqo(con, s("fulltext.search", "quokka")), 2) # stemmed
  expect_equal(n_oqo(con, s("fulltext.search.exact", "quokkas")), 2)
  expect_equal(n_oqo(con, s("fulltext.search", "\"quokkas were counted\"")), 2)
  expect_equal(n_oqo(con, s("fulltext.search.exact", "quok*")), 2)
  expect_equal(n_oqo(con, s("title_and_abstract.search", "quokka")), 0)
  expect_equal(n_oqo(con, list(leaf("has_fulltext", TRUE))), 2)
  expect_equal(
    n_oqo(con, list(leaf("has_fulltext", FALSE))),
    n_sql(con, "true") - 2
  )
  # title and abstract are still searched by fulltext.search
  expect_equal(
    n_oqo(con, s("fulltext.search", "forest")),
    n_oqo(con, s("title_and_abstract.search", "forest"))
  )
  # the column is served as it is; only `<prefix>_fulltext` counts
  expect_true("policy_fulltext" %in% openalexAPI:::.api_served_columns(con))
  expect_equal(
    openalexAPI:::.api_fulltext_columns(DBI::dbGetQuery(con, "DESCRIBE works")),
    "policy_fulltext"
  )
})

test_that("title_abstract_keywords.search (OQL \"about\") adds the keywords", {
  con <- local_fixture_con()
  # a keyword that is in no title or abstract
  kw <- DBI::dbGetQuery(
    con,
    "SELECT k FROM (SELECT DISTINCT unnest(regexp_split_to_array(
       lower(oaapi_keywords), '[^a-z]+')) k FROM works)
     WHERE length(k) > 5 AND NOT EXISTS (SELECT 1 FROM works w WHERE
       regexp_matches(lower(concat_ws(' ', w.oaapi_title, w.oaapi_abstract)),
         '\\b' || k || '\\b'))
     ORDER BY k LIMIT 1"
  )$k
  expect_length(kw, 1)
  s <- function(column, v) list(leaf(column, v, "has"))
  n_kw <- n_sql(
    con,
    sprintf("regexp_matches(lower(oaapi_keywords), '\\b%s\\b')", kw)
  )
  expect_gt(n_kw, 0)
  expect_equal(n_oqo(con, s("title_abstract_keywords.search.exact", kw)), n_kw)
  expect_equal(n_oqo(con, s("title_and_abstract.search.exact", kw)), 0)
  # title and abstract still count
  expect_equal(
    n_oqo(con, s("title_abstract_keywords.search.exact", "forest")),
    n_sql(
      con,
      "regexp_matches(concat_ws(' ', oaapi_title, oaapi_abstract, oaapi_keywords), '(?i)\\bforest\\b')"
    )
  )
})
