test_that("id_key normalises every id form, in SQL and in R, identically", {
  ids <- c(
    "https://openalex.org/W123",
    "W123",
    "w123",
    "https://openalex.org/authors/A5023888391",
    "ABC42",
    "wZ7",
    "openalex:W9"
  )
  want <- c("W123", "W123", "W123", "A5023888391", "ABC42", "WZ7", "W9")
  expect_identical(openalexEcosystemCore::eco_id_key(ids), want)

  con <- openalexAPI:::.api_con()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  DBI::dbWriteTable(con, "t", data.frame(x = ids))
  got <- DBI::dbGetQuery(con, "SELECT id_key(x) AS k FROM t")$k
  expect_identical(got, want)
})

test_that("doi_key normalises DOI forms, in SQL and in R, identically", {
  dois <- c(
    "https://doi.org/10.1/ABC",
    "http://dx.doi.org/10.1/abc",
    "doi:10.1/Abc",
    "10.1/abc"
  )
  expect_identical(
    openalexEcosystemCore::eco_normalize_doi(dois),
    rep("10.1/abc", 4)
  )

  con <- openalexAPI:::.api_con()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  DBI::dbWriteTable(con, "t", data.frame(x = dois))
  expect_identical(
    DBI::dbGetQuery(con, "SELECT doi_key(x) AS k FROM t")$k,
    rep("10.1/abc", 4)
  )
})

test_that("a database already open in this session can be opened again", {
  db <- prepare_corpus(
    fixture("corpus_api"),
    cache_dir = withr::local_tempdir()
  )
  con1 <- openalexAPI:::.api_open(db)
  on.exit(DBI::dbDisconnect(con1, shutdown = TRUE), add = TRUE)
  con2 <- openalexAPI:::.api_open(db)
  on.exit(DBI::dbDisconnect(con2), add = TRUE)
  expect_gt(DBI::dbGetQuery(con2, "SELECT count(*) AS n FROM works")$n, 0)
})
