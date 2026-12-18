# The web page's URL logic (inst/www/query.js), run with V8, and the URLs it
# builds checked against the server

page_js <- function() {
  skip_if_not_installed("V8")
  ctx <- V8::v8()
  ctx$source(system.file("www", "query.js", package = "openalexAPI"))
  ctx
}
build <- function(ctx, form, page = NULL) {
  ctx$call(
    "OAQ.buildUrl",
    form,
    page %||% V8::JS("undefined")
  )
}
query_of <- function(url) httr2::url_parse(paste0("http://x", url))$query

test_that("page URLs carry view parameters, copied URLs only the query", {
  ctx <- page_js()
  f <- list(
    mode = "classic",
    filter = " type:article , publication_year:>2000 ",
    search = "coral bleaching",
    exact = FALSE,
    groupBy = "",
    sort = "",
    perPage = 50
  )
  u <- build(ctx, f, 2)
  q <- query_of(u)
  expect_match(u, "^/works\\?")
  expect_equal(q$filter, "type:article,publication_year:>2000")
  expect_equal(q$search, "coral bleaching")
  expect_equal(q$per_page, "50")
  expect_equal(q$page, "2")
  expect_match(q$select, "relevance_score")

  copy <- query_of(build(ctx, f))
  expect_equal(names(copy), c("filter", "search"))

  f$exact <- TRUE
  expect_equal(names(query_of(build(ctx, f))), c("filter", "search.exact"))
  f$groupBy <- "type"
  g <- query_of(build(ctx, f, 1))
  expect_equal(g$group_by, "type")
  expect_null(g$select)

  o <- build(
    ctx,
    list(
      mode = "oql",
      oql = " works where year >= 2000 ",
      sort = "cited_by_count:desc"
    )
  )
  expect_equal(
    query_of(o),
    list(oql = "works where year >= 2000", sort = "cited_by_count:desc")
  )
  expect_error(build(ctx, list(mode = "oql", oql = "  ")), "OQL")
})

test_that("only the corpus's columns are selected", {
  # a corpus without cited_by_count (e.g. one imported from Zenodo) refuses it in `select`
  ctx <- page_js()
  f <- list(
    mode = "classic",
    filter = "",
    search = "x",
    exact = FALSE,
    groupBy = "",
    sort = "",
    perPage = 25
  )
  build_cols <- function(cols) ctx$call("OAQ.buildUrl", f, 1, cols)
  sel <- strsplit(
    query_of(build_cols(c("id", "display_name", "type", "doi")))$select,
    ","
  )[[1]]
  expect_equal(sel, c("id", "display_name", "type", "doi", "relevance_score"))
  expect_match(query_of(build(ctx, f, 1))$select, "cited_by_count") # columns unknown: all
})

test_that("group keys become filter values; grouped responses are recognised", {
  ctx <- page_js()
  expect_equal(
    ctx$call("OAQ.groupFilterValue", "https://openalex.org/types/article"),
    "article"
  )
  expect_equal(
    ctx$call("OAQ.groupFilterValue", "https://openalex.org/countries/CH"),
    "CH"
  )
  expect_equal(
    ctx$call(
      "OAQ.groupFilterValue",
      "https://openalex.org/source-types/ebook%20platform"
    ),
    "ebook platform"
  )
  expect_equal(
    ctx$call("OAQ.groupFilterValue", "https://openalex.org/T10341"),
    "https://openalex.org/T10341"
  )
  expect_true(ctx$call(
    "OAQ.isGrouped",
    list(meta = list(groups_count = 0L), group_by = list())
  ))
  expect_false(ctx$call(
    "OAQ.isGrouped",
    V8::JS('({meta: {groups_count: null}, results: []})')
  ))
  expect_equal(
    ctx$call("OAQ.parseBody", "<html>bad gateway</html>", 502L)$message,
    "HTTP 502: <html>bad gateway</html>"
  )
  expect_equal(ctx$call("OAQ.parseBody", '{"a":1}', 200L), list(a = 1L))
})

test_that("several Group by menus and clicks on nested groups", {
  ctx <- page_js()
  expect_equal(
    ctx$call("OAQ.groupByValue", list("type", "", "publication_year")),
    "type,publication_year"
  )
  expect_equal(ctx$call("OAQ.groupByValue", list("type", "type")), "type")
  expect_equal(ctx$call("OAQ.groupByValue", list("", "")), "")
  expect_equal(
    ctx$call(
      "OAQ.narrowFilter",
      " is_oa:true ",
      list("type", "authorships.countries"),
      list(
        "https://openalex.org/types/article",
        "https://openalex.org/countries/CH"
      )
    ),
    "is_oa:true,type:article,authorships.countries:CH"
  )
  expect_equal(
    ctx$call("OAQ.narrowFilter", "", list("policy_doc_type", "x"), list("Law")),
    "policy_doc_type:Law"
  )
  expect_equal(
    build(
      ctx,
      list(
        mode = "classic",
        groupBy = "type,publication_year",
        filter = "",
        search = "",
        perPage = 25
      ),
      1
    ),
    "/works?group_by=type%2Cpublication_year&per_page=25&page=1"
  )
})

test_that("the URLs the page builds are accepted by the server", {
  skip_on_cran()
  skip_if_offline("api.openalex.org") # classic URLs and OQL are translated
  ctx <- page_js()
  url <- local_server()
  forms <- list(
    list(
      mode = "classic",
      filter = "type:article",
      search = "forest",
      exact = FALSE,
      groupBy = "",
      sort = "",
      perPage = 25
    ),
    list(
      mode = "classic",
      filter = "",
      search = "defor*",
      exact = TRUE,
      groupBy = "authorships.countries",
      sort = "key:asc",
      perPage = 25
    ),
    list(
      mode = "classic",
      filter = "",
      search = "",
      exact = FALSE,
      groupBy = "type,publication_year",
      sort = "",
      perPage = 25
    ),
    list(
      mode = "oql",
      oql = "works where type is article and year >= 2005",
      sort = "publication_year:desc",
      perPage = 25
    )
  )
  for (f in forms) {
    page <- call_api(url, build(ctx, f, 1))
    expect_equal(page$status, 200, label = build(ctx, f, 1))
    copy <- call_api(url, build(ctx, f))
    expect_equal(copy$status, 200, label = build(ctx, f))
    expect_equal(copy$json$meta$count, page$json$meta$count)
    # a copied records URL returns full records, not the page's columns
    if (length(copy$json$results)) {
      expect_true("abstract_inverted_index" %in% names(copy$json$results[[1]]))
    }
  }
})

test_that("the query builder writes OQO as OpenAlex does", {
  ctx <- page_js()
  leaf_js <- function(row) ctx$call("OAQ.builderLeaf", row)
  expect_equal(
    leaf_js(list(
      field = "type",
      kind = "text",
      op = "is",
      value = " article "
    )),
    list(column_id = "type", value = "article")
  )
  expect_equal(
    leaf_js(list(
      field = "publication_year",
      kind = "number",
      op = ">=",
      value = "2000"
    )),
    list(column_id = "publication_year", value = 2000L, operator = ">=")
  )
  expect_equal(
    leaf_js(list(
      field = "open_access.is_oa",
      kind = "boolean",
      value = "false",
      not = TRUE
    )),
    list(column_id = "open_access.is_oa", value = FALSE, is_negated = TRUE)
  )
  expect_equal(
    leaf_js(list(
      field = "fulltext.search",
      kind = "search",
      op = "is",
      value = "coral reef"
    )),
    list(column_id = "fulltext.search", value = "coral reef", operator = "has")
  )
  expect_null(leaf_js(list(field = "type", kind = "text", value = "")))
  expect_null(leaf_js(list(field = "", kind = "text", value = "x")))
  oqo <- jsonlite::fromJSON(
    ctx$call(
      "(function (g, b) { return JSON.stringify(OAQ.builderOqo(g, b)); })",
      list(
        list(
          join = "or",
          rows = list(
            list(field = "type", kind = "text", value = "article"),
            list(field = "type", kind = "text", value = "book"),
            list(field = "type", kind = "text", value = "")
          )
        ),
        list(
          join = "and",
          rows = list(
            list(
              field = "publication_year",
              kind = "number",
              op = "<",
              value = "2010"
            )
          )
        ),
        list(join = "and", rows = list())
      ),
      "type,publication_year"
    ),
    simplifyVector = FALSE
  )
  expect_equal(oqo$filter_rows[[1]]$join, "or")
  expect_length(oqo$filter_rows[[1]]$filters, 2)
  expect_equal(oqo$filter_rows[[2]]$operator, "<")
  expect_equal(
    vapply(oqo$group_by, `[[`, "", "column_id"),
    c("type", "publication_year")
  )
  expect_equal(ctx$call("OAQ.builderOqo", list(), ""), list(get_rows = "works"))
  expect_equal(ctx$call("OAQ.kindOps", "date")[[3]][[1]], ">=")
  # the URL: the OQO at the root, with the view parameters
  url <- build(
    ctx,
    list(
      mode = "builder",
      groups = list(list(
        join = "and",
        rows = list(
          list(field = "type", kind = "text", value = "article")
        )
      )),
      groupBy = "",
      sort = "",
      perPage = 25
    ),
    1
  )
  q <- query_of(url)
  expect_match(url, "^/\\?")
  expect_equal(
    jsonlite::fromJSON(q$oqo, simplifyVector = FALSE)$filter_rows[[1]]$value,
    "article"
  )
  expect_equal(q$per_page, "25")
})

test_that("a query carried into the builder or the classic form", {
  ctx <- page_js()
  to_builder <- function(oqo) {
    jsonlite::fromJSON(
      ctx$call(
        "(function (o, k) { return JSON.stringify(OAQ.oqoToBuilder(o, k)); })",
        oqo,
        list(publication_year = "number", fulltext.search = "search")
      ),
      simplifyVector = FALSE
    )
  }
  g <- to_builder(list(
    get_rows = "works",
    filter_rows = list(
      list(
        join = "or",
        filters = list(
          list(column_id = "type", value = "article"),
          list(column_id = "type", value = "book", is_negated = TRUE)
        )
      ),
      list(column_id = "publication_year", value = 2005L, operator = ">="),
      list(
        column_id = "fulltext.search",
        value = "coral reef",
        operator = "has"
      )
    )
  ))
  expect_length(g, 3) # a line per plain condition, then the OR group
  expect_equal(
    g[[1]]$rows[[1]][c("field", "kind", "op", "value")],
    list(field = "publication_year", kind = "number", op = ">=", value = "2005")
  )
  expect_equal(g[[2]]$rows[[1]]$op, "has")
  expect_equal(g[[3]]$join, "or")
  expect_true(g[[3]]$rows[[2]]$not)
  # what the builder cannot show
  expect_null(to_builder(list(
    filter_rows = list(list(
      join = "and",
      filters = list(list(join = "or", filters = list()))
    ))
  )))
  expect_null(to_builder(list(
    filter_rows = list(
      list(
        column_id = "cites",
        value = list(get_rows = "works"),
        operator = "in"
      )
    )
  )))
  expect_equal(to_builder(list(get_rows = "works")), list())
  c1 <- ctx$call(
    "OAQ.parseClassic",
    "/works?filter=type:article|book,publication_year:2005-&search.exact=coral reef&group_by=type&sort=cited_by_count:desc"
  )
  expect_equal(c1$filter, "type:article|book,publication_year:2005-")
  expect_equal(c1$search, "coral reef")
  expect_true(c1$exact)
  expect_equal(c1$groupBy, "type")
  expect_equal(c1$sort, "cited_by_count:desc")
  expect_equal(ctx$call("OAQ.parseClassic", "/works")$filter, "")
})

test_that("page links fill the form again", {
  ctx <- page_js()
  round <- function(f) {
    jsonlite::fromJSON(
      ctx$call(
        "(function (f) { return JSON.stringify(OAQ.readLink(OAQ.pageLink(f))); })",
        f
      ),
      simplifyVector = FALSE
    )
  }
  c1 <- round(list(
    mode = "classic",
    search = "coral & reef",
    exact = TRUE,
    filter = "type:article|book,publication_year:2005-",
    groupBy = "type,publication_year",
    sort = "count:desc",
    perPage = 50
  ))
  expect_equal(c1$mode, "classic")
  expect_equal(c1$search, "coral & reef")
  expect_true(c1$exact)
  expect_equal(c1$filter, "type:article|book,publication_year:2005-")
  expect_equal(c1$groupBy, "type,publication_year")
  expect_equal(c1$sort, "count:desc")
  expect_equal(c1$perPage, 50)
  o1 <- round(list(
    mode = "oql",
    oql = "get works about coral, most cited first"
  ))
  expect_equal(o1$oql, "get works about coral, most cited first")
  expect_equal(o1$groupBy, "")
  b1 <- round(list(
    mode = "builder",
    groups = list(list(
      join = "or",
      rows = list(
        list(field = "type", kind = "text", value = "article"),
        list(field = "type", kind = "text", value = "book")
      )
    )),
    groupBy = "type"
  ))
  expect_equal(b1$oqo$filter_rows[[1]]$join, "or")
  expect_equal(b1$groupBy, "type")
  expect_null(ctx$call("OAQ.readLink", "?filter=type:article"))
  expect_null(ctx$call("OAQ.readLink", ""))
  expect_null(ctx$call("OAQ.readLink", "?mode=builder&oqo=%7Bbroken")$oqo)
})

test_that("the filter string splits into chips", {
  ctx <- page_js()
  expect_equal(
    unlist(ctx$call(
      "OAQ.filterTerms",
      " type:article , ,publication_year:>2000,"
    )),
    c("type:article", "publication_year:>2000")
  )
  expect_length(ctx$call("OAQ.filterTerms", ""), 0)
})

test_that("facet ticks add and remove filter values", {
  ctx <- page_js()
  f <- "type:article,publication_year:>2000"
  expect_equal(
    unlist(ctx$call("OAQ.filterValues", "type:article|book", "type")),
    c("article", "book")
  )
  expect_length(ctx$call("OAQ.filterValues", f, "language"), 0)
  # a tick adds a value (or), a second tick on it removes it
  f2 <- ctx$call("OAQ.toggleFilterValue", f, "type", "book")
  expect_equal(f2, "publication_year:>2000,type:article|book")
  expect_equal(
    ctx$call("OAQ.toggleFilterValue", f2, "type", "Article"),
    "publication_year:>2000,type:book"
  )
  expect_equal(
    ctx$call("OAQ.toggleFilterValue", "type:book", "type", "book"),
    ""
  )
  # `type_x` is another column
  expect_equal(
    ctx$call("OAQ.toggleFilterValue", "type_x:1", "type", "a"),
    "type_x:1,type:a"
  )
  # a year range replaces every publication_year term
  expect_equal(
    ctx$call(
      "OAQ.setFilterTerm",
      "publication_year:>2000,type:article,publication_year:<2010",
      "publication_year",
      "2001-2005"
    ),
    "type:article,publication_year:2001-2005"
  )
  expect_equal(
    ctx$call("OAQ.setFilterTerm", f, "publication_year", ""),
    "type:article"
  )
})

test_that("facet exports are CSV with quoting", {
  ctx <- page_js()
  csv <- ctx$call(
    "OAQ.toCsv",
    list(
      list("key", "key_display_name", "count"),
      list("https://openalex.org/I1", "Univ, \"Main\"", 3),
      list("x", "", 1)
    )
  )
  expect_equal(
    csv,
    "key,key_display_name,count\r\nhttps://openalex.org/I1,\"Univ, \"\"Main\"\"\",3\r\nx,,1\r\n"
  )
})
