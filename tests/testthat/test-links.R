# A project folder: corpus_jq as parquet/ and a link table next to it, with
# OpenAlex-typed links and Zenodo-style relations OpenAlex has no type for
local_links_project <- function(env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  file.copy(fixture("corpus_jq"), dir, recursive = TRUE)
  corpus <- file.path(dir, "parquet")
  file.rename(file.path(dir, "corpus_jq"), corpus)
  con <- openalexAPI:::.api_con()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  ids <- DBI::dbGetQuery(
    con,
    paste0(
      "SELECT id FROM read_parquet('",
      corpus,
      "/**/*.parquet') ORDER BY id LIMIT 3"
    )
  )$id
  lt <- function(x) {
    ifelse(is.na(x), NA, paste0("https://openalex.org/link-types/", x))
  }
  links <- data.frame(
    origin = c(
      ids[1],
      ids[2],
      ids[3],
      ids[1],
      "https://doi.org/10.5281/zenodo.1"
    ),
    target = c(
      ids[2],
      ids[3],
      "https://doi.org/10.1/X",
      "isbn:9780000000000",
      ids[1]
    ),
    link_type = lt(c("citation", "part", "part", NA, NA)),
    relation = c(
      NA,
      "IsPartOf",
      "IsPartOf",
      "IsSupplementTo",
      "IsDocumentedBy"
    ),
    origin_in_corpus = c(TRUE, TRUE, TRUE, TRUE, FALSE),
    target_in_corpus = c(TRUE, TRUE, FALSE, FALSE, TRUE),
    zenodo_relation_declared = c(
      NA,
      "isPartOf",
      "isPartOf",
      "isSupplementTo",
      "documents"
    )
  )
  for (q in c("a", "b")) {
    # the same rows in two partitions: served once
    d <- file.path(dir, "links", paste0("query=", q))
    dir.create(d, recursive = TRUE)
    DBI::dbWriteTable(con, "l", links, overwrite = TRUE)
    DBI::dbExecute(
      con,
      paste0("COPY l TO '", d, "/data.parquet' (FORMAT parquet)")
    )
  }
  list(corpus = corpus, ids = ids)
}

local_links_ctx <- function(corpus, env = parent.frame()) {
  db <- prepare_corpus(
    corpus,
    cache_dir = withr::local_tempdir(.local_envir = env)
  )
  con <- openalexAPI:::.api_open(db)
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE), envir = env)
  served <- DBI::dbGetQuery(con, "DESCRIBE links")$column_name
  list(con = con, links_served = served[!startsWith(served, "oaapi_")])
}

links_get <- function(ctx, ...) {
  jsonlite::fromJSON(
    openalexAPI:::.api_links(ctx, list(...)),
    simplifyVector = FALSE
  )
}

test_that("the link table next to the corpus is served, filtered and grouped", {
  p <- local_links_project()
  ctx <- local_links_ctx(p$corpus)
  ids <- p$ids

  all <- links_get(ctx)
  expect_equal(all$meta$count, 5)
  expect_named(
    all$results[[1]],
    c(
      "origin",
      "target",
      "link_type",
      "relation",
      "origin_in_corpus",
      "target_in_corpus",
      "zenodo_relation_declared"
    )
  )

  # any ID form; a short link type
  bare <- sub("^.*/", "", ids[2])
  expect_equal(links_get(ctx, filter = paste0("target:", bare))$meta$count, 1)
  r <- links_get(
    ctx,
    filter = paste0("origin:", tolower(bare), ",link_type:part")
  )
  expect_equal(r$meta$count, 1)
  expect_equal(r$results[[1]]$target, ids[3])
  expect_equal(
    links_get(
      ctx,
      filter = "link_type:https://openalex.org/link-types/part"
    )$meta$count,
    2
  )

  # DOIs in any form, other schemes as stored
  expect_equal(links_get(ctx, filter = "target:10.1/x")$meta$count, 1)
  expect_equal(
    links_get(ctx, filter = "origin:doi:10.5281/ZENODO.1")$meta$count,
    1
  )
  expect_equal(
    links_get(ctx, filter = "target:isbn:9780000000000")$meta$count,
    1
  )

  # relations OpenAlex has no type for; null, OR, negation (NULL-safe)
  expect_equal(links_get(ctx, filter = "link_type:null")$meta$count, 2)
  expect_equal(
    links_get(
      ctx,
      filter = "relation:issupplementto|IsDocumentedBy"
    )$meta$count,
    2
  )
  expect_equal(links_get(ctx, filter = "relation:null")$meta$count, 1)
  expect_equal(links_get(ctx, filter = "link_type:!part")$meta$count, 3)
  expect_equal(
    links_get(
      ctx,
      filter = "target_in_corpus:false,origin_in_corpus:true"
    )$meta$count,
    2
  )

  # group_by, with missing values as `unknown`
  g <- links_get(ctx, group_by = "link_type")
  keys <- vapply(g$group_by, `[[`, "", "key")
  counts <- vapply(g$group_by, `[[`, 0, "count")
  expect_equal(
    stats::setNames(counts, keys),
    c(
      "https://openalex.org/link-types/part" = 2,
      unknown = 2,
      "https://openalex.org/link-types/citation" = 1
    )
  )
  expect_equal(g$group_by[[1]]$key_display_name, "part")

  # paging, select, sort
  p1 <- links_get(
    ctx,
    per_page = "2",
    cursor = "*",
    select = "origin,target",
    sort = "target:desc"
  )
  expect_length(p1$results, 2)
  expect_named(p1$results[[1]], c("origin", "target"))
  p2 <- links_get(
    ctx,
    per_page = "2",
    cursor = p1$meta$next_cursor,
    select = "origin,target",
    sort = "target:desc"
  )
  p3 <- links_get(
    ctx,
    per_page = "2",
    cursor = p2$meta$next_cursor,
    select = "origin,target",
    sort = "target:desc"
  )
  expect_null(p3$meta$next_cursor)
  targets <- vapply(c(p1$results, p2$results, p3$results), `[[`, "", "target")
  expect_equal(targets, sort(targets, decreasing = TRUE, method = "radix"))
})

test_that("/links refuses what it does not know", {
  p <- local_links_project()
  ctx <- local_links_ctx(p$corpus)
  expect_error(links_get(ctx, filter = "cites:W1"), "no filter `cites`")
  expect_error(links_get(ctx, filter = "origin"), "key:value")
  expect_error(
    links_get(ctx, filter = "origin_in_corpus:yes"),
    "true, false or null"
  )
  expect_error(links_get(ctx, group_by = "origin"), "cannot group by")
  expect_error(links_get(ctx, search = "x"), "does not take `search`")
  expect_error(links_get(ctx, sort = "zenodo_relation_declared"), "sorts by")
})

test_that("a corpus without a link table serves an empty one", {
  ctx <- local_links_ctx(fixture("corpus_jq"))
  r <- links_get(ctx)
  expect_equal(r$meta$count, 0)
  expect_length(r$results, 0)
  expect_true(all(
    names(openalexEcosystemCore::standard_link_columns()) %in% ctx$links_served
  ))
})

test_that("link_key() in SQL and R agree", {
  con <- openalexAPI:::.api_con()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  x <- c(
    "https://openalex.org/W12",
    "w12",
    "https://doi.org/10.1/AB",
    "doi:10.1/ab",
    "10.1/Ab",
    "isbn:978",
    "https://example.org/x",
    "zenodo:5",
    "openalex:w12"
  )
  sql <- DBI::dbGetQuery(
    con,
    paste0(
      "SELECT link_key(x) AS k FROM (SELECT unnest(",
      openalexEcosystemCore::eco_sql_list(x),
      ") AS x, generate_subscripts(",
      openalexEcosystemCore::eco_sql_list(x),
      ", 1) AS i) ORDER BY i"
    )
  )$k
  expect_equal(sql, openalexAPI:::.api_link_key(x))
  expect_equal(
    sql[1:5],
    c("W12", "W12", "doi:10.1/ab", "doi:10.1/ab", "doi:10.1/ab")
  )
  expect_equal(sql[9], "W12")
})

test_that("GET /links and /corpus over HTTP", {
  skip_on_cran()
  p <- local_links_project()
  url <- local_server(p$corpus)
  r <- call_api(url, "/links?filter=link_type:part|null&group_by=relation")
  expect_equal(r$status, 200)
  expect_equal(r$json$meta$count, 4)
  expect_equal(call_api(url, "/links?filter=nope:1")$status, 400)
  expect_equal(call_api(url, "/corpus")$json$links, 5)
})
