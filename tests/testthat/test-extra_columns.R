# Extra columns `<prefix>_<name>` (STANDARD.md S5): filters, search, groups, sort

# The fixture with extra columns of each type, prepared once per test
local_extra_corpus <- function(env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  con0 <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con0, shutdown = TRUE), add = TRUE)
  DBI::dbExecute(
    con0,
    sprintf(
      "COPY (SELECT *,
         CASE WHEN publication_year %% 2 = 0 THEN 'Law' ELSE 'policy' END AS policy_doc_type,
         CASE WHEN type = 'article' THEN ['Marine Protected Areas', 'fisheries'] ELSE [] END AS policy_tags,
         CAST(publication_year %% 7 AS INTEGER) AS overton_citation_count,
         publication_year > 2010 AS zenodo_open,
         publication_date AS policy_date,
         {'a': 1} AS policy_meta,
         'x' AS foo_bar
       FROM read_parquet('%s/*/*.parquet', union_by_name = true))
       TO '%s/w.parquet' (FORMAT parquet)",
      fixture("corpus_jq"),
      dir
    )
  )
  dir
}

test_that("extra columns filter, search, sort and group by type", {
  dir <- local_extra_corpus()
  con <- openalexAPI:::.api_open(prepare_corpus(
    dir,
    cache_dir = withr::local_tempdir(),
    verbose = FALSE
  ))
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  # text: ignoring case; OR via the tree
  expect_equal(
    n_oqo(con, list(leaf("policy_doc_type", "law"))),
    n_sql(con, "policy_doc_type = 'Law'")
  )
  # lists: any element; words of a phrase within one element
  expect_equal(
    n_oqo(con, list(leaf("policy_tags", "FISHERIES"))),
    n_sql(con, "type = 'article'")
  )
  expect_equal(
    n_oqo(con, list(leaf("policy_tags.search", "\"protected areas\"", "has"))),
    n_sql(con, "type = 'article'")
  )
  expect_equal(
    n_oqo(con, list(leaf("policy_tags.search", "\"areas fisheries\"", "has"))),
    0
  )
  expect_equal(
    n_oqo(con, list(leaf("policy_doc_type.search", "law", "has"))),
    n_sql(con, "policy_doc_type = 'Law'")
  )
  # numbers: ranges, values as strings (as OpenAlex's translator gives them)
  expect_equal(
    n_oqo(
      con,
      list(
        leaf("overton_citation_count", "2", ">="),
        leaf("overton_citation_count", "4", "<=")
      )
    ),
    n_sql(con, "overton_citation_count BETWEEN 2 AND 4")
  )
  # true/false, missing, dates
  expect_equal(
    n_oqo(con, list(leaf("zenodo_open", TRUE))),
    n_sql(con, "zenodo_open")
  )
  expect_equal(
    n_oqo(con, list(leaf("policy_date", "2015-01-01", ">="))),
    n_sql(con, "policy_date >= DATE '2015-01-01'")
  )
  # structs are only served; unregistered prefixes are not extra columns
  reg <- names(openalexAPI:::.api_registry_works(con))
  expect_false("policy_meta" %in% reg)
  expect_false("foo_bar" %in% reg)
  expect_true(all(
    c("policy_doc_type", "policy_tags.search.exact", "policy_date") %in% reg
  ))
  # group_by and sort
  ctx <- list(
    con = con,
    columns = DBI::dbGetQuery(con, "DESCRIBE works")$column_name,
    served = openalexAPI:::.api_served_columns(con)
  )
  run <- function(oqo, view = list()) {
    jsonlite::fromJSON(
      openalexAPI:::.api_execute(ctx, c(list(get_rows = "works"), oqo), view),
      simplifyVector = FALSE
    )
  }
  g <- run(list(group_by = list(list(column_id = "policy_tags"))))$group_by
  expect_setequal(
    vapply(g, `[[`, "", "key"),
    c("Marine Protected Areas", "fisheries")
  )
  g <- run(list(
    group_by = list(
      list(column_id = "policy_doc_type"),
      list(column_id = "zenodo_open")
    )
  ))$group_by
  expect_equal(
    sum(vapply(g, `[[`, 0, "count")),
    n_sql(con, "true")
  )
  r <- run(
    list(
      sort_by = list(list(
        column_id = "overton_citation_count",
        direction = "desc"
      ))
    ),
    list(per_page = 3, select = "overton_citation_count")
  )
  expect_equal(r$results[[1]]$overton_citation_count, 6)
})

test_that("translations invalid only by prefixed columns are used", {
  ok <- function(...) {
    openalexAPI:::.api_only_extra_columns(list(
      oqo = list(get_rows = "works"),
      validation = list(valid = FALSE, errors = list(...))
    ))
  }
  col <- function(name, what = "is not a valid column.") {
    list(type = "invalid_column", message = sprintf("'%s' %s", name, what))
  }
  expect_true(ok(col("policy_doc_type")))
  expect_true(ok(
    col("policy_tags.search"),
    col("zenodo_access_status", "is not a groupable column on 'works'")
  ))
  expect_false(ok(col("no_such")))
  expect_false(ok(col("policy_x"), list(type = "parse_error", message = "x")))
  expect_false(ok())
})

test_that("classic URLs reach extra columns through the server", {
  skip_if_offline("api.openalex.org")
  dir <- local_extra_corpus()
  url <- local_server(dir)
  r <- call_api(
    url,
    "/works?filter=policy_doc_type:law|policy,overton_citation_count:>2&group_by=zenodo_open"
  )
  expect_equal(r$status, 200)
  con <- openalexAPI:::.api_open(prepare_corpus(
    dir,
    cache_dir = withr::local_tempdir(),
    verbose = FALSE
  ))
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  expect_equal(r$json$meta$count, n_sql(con, "overton_citation_count > 2"))
  # a column the corpus lacks: a 400 from the compiler
  bad <- call_api(url, "/works?filter=policy_nothing:1")
  expect_equal(bad$status, 400)
  # OQL cannot name them: OpenAlex's parse error is passed through
  oql <- call_api(url, "/?oql=works%20where%20policy_doc_type%20is%20(law)")
  expect_equal(oql$status, 400)
})
