# group_bys: several groupings of the same works, each on its own (facets)

test_that("group_bys counts each column on its own, as OpenAlex", {
  url <- local_server()
  ref <- local_fixture_con()
  oqo <- utils::URLencode(
    '{"get_rows":"works","filter_rows":[{"column_id":"publication_year","value":2005,"operator":">="}]}',
    reserved = TRUE
  )
  r <- call_api(
    url,
    paste0("/?oqo=", oqo, "&group_bys=type,publication_year&per_page=3")
  )
  expect_equal(r$status, 200L)
  j <- r$json
  expect_equal(j$meta$count, n_sql(ref, "publication_year >= 2005"))
  expect_null(j$results)
  expect_length(j$group_by, 0)
  expect_equal(
    vapply(j$group_bys, `[[`, "", "group_by_key"),
    c("type", "publication_year")
  )
  # each list: per_page groups, largest first, counts as in SQL
  types <- j$group_bys[[1]]$groups
  expect_length(types, 3)
  want <- DBI::dbGetQuery(
    ref,
    "SELECT type, count(*) AS n FROM works WHERE publication_year >= 2005
     GROUP BY type ORDER BY n DESC, type LIMIT 3"
  )
  expect_equal(vapply(types, `[[`, "", "key_display_name"), want$type)
  expect_equal(vapply(types, `[[`, 1L, "count"), as.integer(want$n))
  years <- j$group_bys[[2]]$groups
  expect_true(all(
    as.integer(vapply(years, `[[`, "", "key")) >= 2005
  ))
  # the same as group_by, one column at a time
  oqo_g <- utils::URLencode(
    '{"get_rows":"works","filter_rows":[{"column_id":"publication_year","value":2005,"operator":">="}],"group_by":[{"column_id":"publication_year"}]}',
    reserved = TRUE
  )
  g <- call_api(url, paste0("/?oqo=", oqo_g, "&per_page=3"))$json
  expect_equal(years, g$group_by)
})

test_that("group_bys takes a search, :include_unknown, and refuses mixes", {
  url <- local_server()
  ref <- local_fixture_con()
  oqo <- utils::URLencode(
    '{"get_rows":"works","filter_rows":[{"column_id":"fulltext.search","value":"forest","operator":"has"}]}',
    reserved = TRUE
  )
  j <- call_api(
    url,
    paste0("/?oqo=", oqo, "&group_bys=type,language:include_unknown")
  )$json
  n <- call_api(url, paste0("/?oqo=", oqo, "&per_page=1"))$json$meta$count
  expect_equal(j$meta$count, n)
  sums <- vapply(
    j$group_bys,
    function(g) sum(vapply(g$groups, `[[`, 1L, "count")),
    1
  )
  expect_equal(sums[[1]], n) # one type per work
  expect_equal(sums[[2]], n) # with the works without a language
  # refused: with group_by, sample, cursor, format, or empty
  for (q in c(
    "/works?group_bys=type&group_by=type",
    "/works?group_bys=type&cursor=*",
    "/works?group_bys=type&format=parquet",
    "/works?group_bys=,",
    "/works?group_bys=no_such_column"
  )) {
    expect_equal(call_api(url, q)$status, 400L, label = q)
  }
})
