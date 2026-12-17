# format=parquet: the works of a query, complete, as one Parquet file

read_pq <- function(path, sql = "SELECT * FROM read_parquet(%s)") {
  con <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbGetQuery(con, sprintf(sql, DBI::dbQuoteLiteral(con, path)))
}

download <- function(url, path) {
  file <- withr::local_tempfile(
    fileext = ".parquet",
    .local_envir = parent.frame()
  )
  resp <- httr2::request(paste0(url, path)) |>
    httr2::req_error(is_error = function(r) FALSE) |>
    httr2::req_perform(path = file)
  list(status = httr2::resp_status(resp), resp = resp, file = file)
}

test_that("a query's works download as Parquet, complete and in order", {
  url <- local_server(download_limit = 300)
  ref <- local_fixture_con()
  d <- download(
    url,
    "/works?filter=type:article&sort=publication_year:desc&format=parquet"
  )
  expect_equal(d$status, 200L)
  expect_equal(
    httr2::resp_header(d$resp, "content-type"),
    "application/vnd.apache.parquet"
  )
  expect_match(
    httr2::resp_header(d$resp, "content-disposition"),
    "attachment; filename=\"works-.*[.]parquet\""
  )
  w <- read_pq(d$file, "SELECT id, publication_year FROM read_parquet(%s)")
  expect_equal(nrow(w), n_sql(ref, "type = 'article'"))
  expect_false(is.unsorted(rev(w$publication_year))) # the query's sort
  # every served column, nested ones as they are (no flattening)
  cols <- read_pq(d$file, "DESCRIBE SELECT * FROM read_parquet(%s)")
  served <- openalexAPI:::.api_served_columns(ref)
  expect_setequal(cols$column_name, served)
  expect_match(
    cols$column_type[cols$column_name == "authorships"],
    "^STRUCT\\(.*\\)\\[\\]$"
  )
  # the same works as the JSON answer, any page size
  j <- call_api(url, "/works?filter=type:article&per_page=1")$json
  expect_equal(j$meta$count, nrow(w))
  # OQO at the root, and a search: relevance_score comes along
  oqo <- '{"get_rows":"works","filter_rows":[{"column_id":"fulltext.search","value":"forest","operator":"has"}]}'
  d2 <- download(
    url,
    paste0("/?format=parquet&oqo=", utils::URLencode(oqo, TRUE))
  )
  expect_equal(d2$status, 200L)
  s <- read_pq(d2$file, "SELECT relevance_score FROM read_parquet(%s)")
  expect_gt(nrow(s), 0)
  expect_false(is.unsorted(rev(s$relevance_score)))
})

test_that("downloads over the limit, of groups or in other formats are refused", {
  url <- local_server(download_limit = 300)
  all <- call_api(
    url,
    "/?format=parquet&oqo=%7B%22get_rows%22%3A%22works%22%7D"
  )
  expect_equal(all$status, 400L)
  expect_match(all$json$message, "369 works.*at most 300")
  g <- call_api(url, "/works?group_by=type&format=parquet")
  expect_equal(g$status, 400L)
  expect_match(g$json$message, "group_by")
  csv <- call_api(url, "/works?format=csv")
  expect_equal(csv$status, 400L)
  expect_match(csv$json$message, "only `parquet`")
  expect_equal(call_api(url, "/corpus")$json$download_limit, 300)
})

test_that("download_limit = 0 turns downloads off; it is checked", {
  url <- local_server(download_limit = 0)
  r <- call_api(url, "/works?filter=type:article&format=parquet")
  expect_equal(r$status, 400L)
  expect_match(r$json$message, "turned off")
  expect_error(serve_corpus("x", download_limit = -1), "download_limit")
})
