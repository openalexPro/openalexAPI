# Running an OQO against the prepared corpus and building the OpenAlex-shaped
# response. The JSON of the records is made by DuckDB (to_json) and passed
# through: a round trip through R would change empty arrays, nulls, 64-bit
# integers and nested lists.

#' Parse a classic `sort=` value into OQO `sort_by`
#' @keywords internal
#' @noRd
.api_parse_sort <- function(sort) {
  lapply(strsplit(sort, ",", fixed = TRUE)[[1]], function(s) {
    p <- strsplit(s, ":", fixed = TRUE)[[1]]
    list(column_id = p[[1]], direction = if (length(p) > 1L) p[[2]] else "asc")
  })
}

#' An integer view parameter within limits
#' @keywords internal
#' @noRd
.api_int <- function(x, name, default, min = 1L, max = .Machine$integer.max) {
  if (is.null(x)) {
    return(default)
  }
  v <- suppressWarnings(as.integer(x))
  if (length(v) != 1L || is.na(v) || v < min || v > max) {
    .api_abort(sprintf(
      "`%s` must be a whole number from %d to %d.",
      name,
      min,
      max
    ))
  }
  v
}

#' Run a query and return the response JSON
#'
#' @param ctx The server context (connection, columns).
#' @param oqo The OQO (list).
#' @param view View parameters: `select`, `sort`, `per_page`, `page`, `cursor`.
#' @param oql The OQL text for `meta.x_query`, or `NULL`.
#' @return A JSON string.
#' @keywords internal
#' @noRd
.api_execute <- function(ctx, oqo, view = list(), oql = NULL) {
  t0 <- Sys.time()
  con <- ctx$con
  if (!is.null(view$sort)) {
    oqo$sort_by <- .api_parse_sort(view$sort) # a sibling `sort` wins
  }
  if (!is.null(view$group_bys)) {
    return(.api_execute_group_bys(ctx, oqo, view, t0))
  }
  sql <- oqo_to_sql(oqo, con, ctx$columns)
  drop_temp <- .api_run_prelude(con, sql) # search terms, computed once
  on.exit(drop_temp(), add = TRUE)
  if (!is.null(view$format) && !identical(view$format, "parquet")) {
    .api_abort("`format` takes only `parquet` (the works, complete).")
  }
  if (!is.null(sql$group)) {
    if (!is.null(view$format)) {
      .api_abort(
        "`format=parquet` downloads works; it cannot be combined with `group_by`."
      )
    }
    if (!is.null(oqo$sample)) {
      .api_abort("`sample` cannot be combined with `group_by`.")
    }
    return(.api_execute_groups(ctx, oqo, sql, view, oql, t0))
  }

  per_page <- .api_int(view$per_page, "per_page", 25L, max = 200L)
  cursor <- view$cursor
  offset <- .api_offset(view, per_page)

  from <- paste("(SELECT * FROM works WHERE", sql$where, ")")
  if (!is.null(oqo$sample)) {
    # Every page draws the sample again, so it must be the same each time: a
    # seed (derived from the query when none is given), rows in a fixed order,
    # and one thread (DuckDB repeats a seeded sample only single-threaded)
    n <- .api_int(oqo$sample, "sample", NA_integer_)
    seed <- oqo$seed %||%
      .api_json(oqo[setdiff(names(oqo), c("sort_by", "seed"))])
    seed <- strtoi(substr(.api_md5(as.character(seed)), 1, 7), 16L)
    from <- paste0(
      "(SELECT * FROM (SELECT * FROM works WHERE ",
      sql$where,
      " ORDER BY oaapi_id) USING SAMPLE reservoir(",
      n,
      " ROWS) REPEATABLE (",
      seed,
      "))"
    )
    threads <- DBI::dbGetQuery(con, "SELECT current_setting('threads') AS t")$t
    DBI::dbExecute(con, "SET threads = 1")
    on.exit(DBI::dbExecute(con, paste("SET threads =", threads)), add = TRUE)
  }
  count <- .api_get(con, paste("SELECT count(*) AS n FROM", from, "w"))$n

  order <- sql$order
  if (!length(order) && !is.null(sql$score)) {
    order <- paste0("(", sql$score, ") DESC") # a search: most relevant first
  }
  if (!length(order) && "cited_by_count" %in% ctx$columns) {
    order <- "cited_by_count DESC NULLS LAST"
  }
  order <- c(order, "oaapi_id") # stable paging

  # with a search, records carry `relevance_score`, as in OpenAlex
  cols <- .api_select(
    view$select,
    c(ctx$served, if (!is.null(sql$score)) "relevance_score")
  )
  q <- DBI::dbQuoteIdentifier(con, cols)
  expr <- ifelse(
    cols == "relevance_score",
    paste0("(", sql$score %||% "NULL", ")"),
    q
  )
  if (!is.null(view$format)) {
    return(.api_download(ctx, count, paste(expr, "AS", q), from, order))
  }
  rows <- .api_get(
    con,
    paste0(
      "SELECT to_json(struct_pack(",
      paste0(q, " := ", expr, collapse = ", "),
      "))::VARCHAR AS j ",
      "FROM ",
      from,
      " w ORDER BY ",
      paste(order, collapse = ", "),
      " LIMIT ",
      per_page,
      " OFFSET ",
      offset
    )
  )$j

  next_cursor <- if (!is.null(cursor) && offset + per_page < count) {
    jsonlite::base64_enc(as.character(offset + per_page))
  }
  meta <- list(
    count = count,
    db_response_time_ms = round(
      as.numeric(Sys.time() - t0, units = "secs") * 1000
    ),
    page = if (is.null(cursor)) offset %/% per_page + 1L,
    per_page = per_page,
    next_cursor = next_cursor,
    groups_count = NULL,
    x_query = list(oql = oql, oqo = oqo)
  )
  paste0(
    '{"meta":',
    .api_json(meta),
    ',"results":[',
    paste(rows, collapse = ","),
    ']',
    ',"group_by":[]}'
  )
}

#' A download: all works of the query, complete, as one Parquet file
#'
#' Refused (400) above `ctx$download_limit` works rather than cut short. The
#' file is written to the server's download folder and streamed by the
#' response; files from earlier downloads are removed once an hour old.
#' @return `list(file, name)` for the route to stream.
#' @keywords internal
#' @noRd
.api_download <- function(ctx, count, cols, from, order) {
  limit <- ctx$download_limit %||% Inf
  if (limit == 0) {
    .api_abort("Downloads are turned off on this server.")
  }
  if (count > limit) {
    .api_abort(sprintf(
      "This query has %s works; a download holds at most %s on this server (serve_corpus(download_limit = )). Narrow the query, or page through it with `cursor`.",
      format(count, big.mark = ","),
      format(limit, big.mark = ",")
    ))
  }
  # ponytail: age-based cleanup; a download slower than an hour loses its file
  old <- list.files(ctx$download_dir, full.names = TRUE)
  old <- old[difftime(Sys.time(), file.mtime(old), units = "hours") > 1]
  unlink(old)
  file <- tempfile("works-", ctx$download_dir, ".parquet")
  .api_get(
    ctx$con,
    paste0(
      "COPY (SELECT ",
      paste(cols, collapse = ", "),
      " FROM ",
      from,
      " w ORDER BY ",
      paste(order, collapse = ", "),
      ") TO ",
      DBI::dbQuoteLiteral(ctx$con, file),
      " (FORMAT parquet, COMPRESSION zstd)"
    ),
    exec = TRUE
  )
  list(
    file = file,
    name = sprintf("works-%s.parquet", format(Sys.time(), "%Y%m%d-%H%M%S"))
  )
}

#' Results reachable with `page` (OpenAlex's limit)
#' @keywords internal
#' @noRd
.api_max_paged <- 10000L

#' Row offset from `page` or `cursor` (an opaque base64 offset; `*` starts)
#' @keywords internal
#' @noRd
.api_offset <- function(view, per_page) {
  cursor <- view$cursor
  if (!is.null(cursor) && !is.null(view$page)) {
    .api_abort("Use either `page` or `cursor`, not both.")
  }
  if (is.null(cursor)) {
    # as OpenAlex: pages reach the first 10,000 results, cursors go on (a
    # deep page is a slow OFFSET, and a large page number overflowed)
    page <- .api_int(view$page, "page", 1L)
    if (as.numeric(page) * per_page > .api_max_paged) {
      .api_abort(sprintf(
        "Paging with `page` reaches the first %s results (page x per_page); use `cursor=*` to go further.",
        format(.api_max_paged, big.mark = ",")
      ))
    }
    return((page - 1L) * per_page)
  }
  if (identical(cursor, "*")) {
    return(0L)
  }
  v <- tryCatch(
    as.integer(rawToChar(jsonlite::base64_dec(cursor))),
    error = function(e) NA_integer_,
    warning = function(w) NA_integer_
  )
  if (is.na(v) || v < 0L || v > 2e9) {
    .api_abort("Invalid `cursor`.")
  }
  v
}

#' A grouped query: works counted once per key, as OpenAlex's group_by
#'
#' The response has `group_by` (`key`, `key_display_name`, `count`) and no
#' `results`; `meta.count` is the number of matching works and
#' `meta.groups_count` the number of groups on this page. Sorted by count
#' (descending) unless `sort` says `key` / `count`; 200 groups per page by
#' default.
#' @keywords internal
#' @noRd
.api_execute_groups <- function(ctx, oqo, sql, view, oql, t0, parts = FALSE) {
  con <- ctx$con
  dims <- list()
  d <- sql$group
  while (!is.null(d)) {
    dims <- c(dims, list(d))
    d <- d$inner
  }
  if (length(dims) > 1L && !is.null(view$cursor)) {
    .api_abort(
      "Cursor pagination is not supported with multi-dimensional group_by."
    )
  }
  per_page <- .api_int(view$per_page, "per_page", 200L, max = 200L)
  offset <- .api_offset(view, per_page)
  # The filter runs once: the matching works' keys, then their groups, are
  # temp tables for this request (requests are handled one at a time)
  on.exit(
    DBI::dbExecute(
      con,
      "DROP TABLE IF EXISTS oaapi_m; DROP TABLE IF EXISTS oaapi_g"
    ),
    add = TRUE
  )
  .api_get(
    con,
    paste0(
      "CREATE OR REPLACE TEMP TABLE oaapi_m AS SELECT oaapi_id, list_filter(",
      sql$group$pairs,
      ", lambda p: p.k IS NOT NULL) AS ks",
      paste(
        vapply(
          seq_along(dims)[-1],
          function(i) {
            paste0(
              ", list_filter(",
              dims[[i]]$pairs,
              ", lambda p: p.k IS NOT NULL) AS ks",
              i
            )
          },
          ""
        ),
        collapse = ""
      ),
      " FROM works WHERE ",
      sql$where
    ),
    exec = TRUE
  )
  count <- .api_get(con, "SELECT count(*) AS n FROM oaapi_m")$n
  groups <- paste(
    "SELECT p.g AS g, min(p.k) AS k, min(p.d) AS d, count(DISTINCT oaapi_id) AS n, 0 AS u",
    "FROM (SELECT oaapi_id, unnest(ks) AS p FROM oaapi_m) GROUP BY p.g"
  )
  if (isTRUE(sql$group$include_unknown) || isTRUE(view$include_unknown)) {
    groups <- paste(
      groups,
      "UNION ALL SELECT 'unknown', 'unknown', 'unknown', count(*), 1 FROM oaapi_m",
      "WHERE coalesce(len(ks), 0) = 0 HAVING count(*) > 0"
    )
  }
  if (isTRUE(sql$group$boolean)) {
    groups <- paste(
      groups,
      "UNION ALL SELECT k, k, k, 0, 0 FROM (VALUES ('true'), ('false')) v(k)"
    )
  }
  # a real value `unknown` and the unknown group are one group (their works
  # are disjoint: with a key, without one); the zero rows above merge likewise
  .api_get(
    con,
    paste(
      "CREATE OR REPLACE TEMP TABLE oaapi_g AS",
      "SELECT g, min(k) AS k, min(d) AS d, sum(n) AS n, max(u) AS u FROM (",
      groups,
      ")",
      "GROUP BY g"
    ),
    exec = TRUE
  )
  n_groups <- .api_get(con, "SELECT count(*) AS n FROM oaapi_g")$n
  order <- c(sql$order %||% "n DESC", "k ASC")
  rows <- .api_get(
    con,
    paste0(
      "SELECT g, k AS key, d AS key_display_name, n AS count FROM oaapi_g ",
      "ORDER BY ",
      paste(order, collapse = ", "),
      " LIMIT ",
      per_page,
      " OFFSET ",
      offset
    )
  )
  next_cursor <- if (!is.null(view$cursor) && offset + per_page < n_groups) {
    jsonlite::base64_enc(as.character(offset + per_page))
  }
  meta <- list(
    count = count,
    db_response_time_ms = round(
      as.numeric(Sys.time() - t0, units = "secs") * 1000
    ),
    page = if (is.null(view$cursor)) offset %/% per_page + 1L,
    per_page = per_page,
    next_cursor = next_cursor,
    groups_count = nrow(rows),
    x_query = list(oql = oql, oqo = oqo)
  )
  rows$count <- as.integer(rows$count)
  if (length(dims) > 1L) {
    rows$groups <- .api_nested_groups(
      con,
      rows$g,
      2L,
      length(dims),
      per_page,
      order
    )
  }
  rows$g <- NULL
  groups <- if (nrow(rows)) .api_json(rows, na = "null") else "[]"
  if (parts) {
    return(list(count = count, groups = groups))
  }
  paste0('{"meta":', .api_json(meta), ',"group_by":', groups, '}')
}

#' `group_bys`: several groupings of the same works, each on its own
#'
#' As OpenAlex (`/works?group_bys=publication_year,type`): one list of groups
#' per column under `group_bys` (`group_by_key`, `groups`), each at most
#' `per_page` long (default 200), `group_by` empty, no `results`;
#' `meta.count` is the number of matching works. A column may end in
#' `:include_unknown`. The search terms are computed once for all columns.
#' The web page's facets come from this.
#' @keywords internal
#' @noRd
.api_execute_group_bys <- function(ctx, oqo, view, t0) {
  if (!is.null(oqo$group_by)) {
    .api_abort("Use either `group_by` or `group_bys`, not both.")
  }
  if (!is.null(oqo$sample) || !is.null(view$format) || !is.null(view$cursor)) {
    .api_abort(
      "`group_bys` cannot be combined with `sample`, `format` or `cursor`."
    )
  }
  keys <- trimws(strsplit(view$group_bys, ",", fixed = TRUE)[[1]])
  keys <- unique(keys[nzchar(keys)])
  if (!length(keys)) {
    .api_abort("`group_bys` names no column.")
  }
  if (length(keys) > 20L) {
    .api_abort("`group_bys` takes at most 20 columns.")
  }
  view$page <- NULL # each list starts at its first group
  sqls <- lapply(keys, function(k) {
    o <- oqo
    o$group_by <- list(list(column_id = sub(":include_unknown$", "", k)))
    oqo_to_sql(o, ctx$con, ctx$columns)
  })
  # the filter compiles alike for every column: its search terms run once
  drop_temp <- .api_run_prelude(ctx$con, sqls[[1]])
  on.exit(drop_temp(), add = TRUE)
  count <- NULL
  lists <- vapply(
    seq_along(keys),
    function(i) {
      v <- view
      v$include_unknown <- if (grepl(":include_unknown$", keys[[i]])) TRUE
      r <- .api_execute_groups(ctx, oqo, sqls[[i]], v, NULL, t0, parts = TRUE)
      count <<- r$count
      paste0(
        '{"group_by_key":',
        .api_json(sub(":include_unknown$", "", keys[[i]])),
        ',"groups":',
        r$groups,
        '}'
      )
    },
    ""
  )
  meta <- list(
    count = count,
    db_response_time_ms = round(
      as.numeric(Sys.time() - t0, units = "secs") * 1000
    ),
    page = 1L,
    per_page = .api_int(view$per_page, "per_page", 200L, max = 200L),
    groups_count = NULL,
    x_query = list(oql = NULL, oqo = oqo)
  )
  paste0(
    '{"meta":',
    .api_json(meta),
    ',"group_by":[],"group_bys":[',
    paste(lists, collapse = ","),
    ']}'
  )
}

#' The further `group_by` dimensions within each group of the page
#'
#' As OpenAlex nests them (core/group_by/buckets.py): each group holds its
#' groups of the next dimension under `groups`, at most `per_page` of them,
#' in the order `order` gives every level. Returns a list of data frames
#' (`key`, `key_display_name`, `count`, and `groups` above the last level),
#' one per path in `parents` (group identities joined by `\x1f`). Works
#' without a value of a dimension are left out from there on.
#' @keywords internal
#' @noRd
.api_nested_groups <- function(con, parents, level, n_dims, per_page, order) {
  if (!length(parents)) {
    return(list())
  }
  ks <- c("ks", paste0("ks", seq_len(n_dims)[-1]))
  # unnest one dimension per level: a cross product per work
  q <- "oaapi_m"
  for (i in seq_len(level)) {
    q <- paste0(
      "(SELECT oaapi_id, ",
      paste0(c(if (i > 1) paste0("p", seq_len(i - 1)), ""), collapse = ", "),
      "unnest(",
      ks[i],
      ") AS p",
      i,
      if (i < level) paste0(", ", paste(ks[(i + 1):level], collapse = ", ")),
      " FROM ",
      q,
      ")"
    )
  }
  parent <- paste0(
    "concat_ws(chr(31), ",
    paste0("p", seq_len(level - 1), ".g", collapse = ", "),
    ")"
  )
  p <- paste0("p", level)
  x <- .api_get(
    con,
    paste0(
      "SELECT parent, g, k AS key, d AS key_display_name, n AS count FROM (",
      "SELECT parent, ",
      p,
      ".g AS g, min(",
      p,
      ".k) AS k, min(",
      p,
      ".d) AS d, count(DISTINCT oaapi_id) AS n, 0 AS u FROM (",
      "SELECT oaapi_id, ",
      parent,
      " AS parent, ",
      p,
      " FROM ",
      q,
      ") WHERE list_contains(",
      openalexEcosystemCore::eco_sql_list(parents),
      ", parent) AND ",
      p,
      ".k IS NOT NULL GROUP BY parent, ",
      p,
      ".g) QUALIFY row_number() OVER (PARTITION BY parent ORDER BY ",
      paste(order, collapse = ", "),
      ") <= ",
      per_page,
      " ORDER BY parent, ",
      paste(order, collapse = ", ")
    )
  )
  x$count <- as.integer(x$count)
  if (level < n_dims && nrow(x)) {
    x$groups <- .api_nested_groups(
      con,
      paste(x$parent, x$g, sep = "\x1f"),
      level + 1L,
      n_dims,
      per_page,
      order
    )
  }
  keep <- setdiff(names(x), c("parent", "g"))
  lapply(parents, function(pa) {
    r <- x[x$parent == pa, keep, drop = FALSE]
    rownames(r) <- NULL
    if (nrow(r)) {
      r
    } else {
      data.frame(
        key = character(0),
        key_display_name = character(0),
        count = integer(0)
      )
    }
  })
}

#' One work by ID (any form), or 404
#' @keywords internal
#' @noRd
.api_single <- function(ctx, id, select = NULL) {
  con <- ctx$con
  q <- DBI::dbQuoteIdentifier(con, .api_select(select, ctx$served))
  is_doi <- grepl(
    "^(doi:|https?://(dx\\.)?doi\\.org/|10\\.)",
    id,
    ignore.case = TRUE
  )
  where <- if (is_doi) {
    paste(
      "oaapi_doi =",
      DBI::dbQuoteLiteral(con, openalexEcosystemCore::eco_normalize_doi(id))
    )
  } else {
    paste(
      "oaapi_id =",
      DBI::dbQuoteLiteral(con, openalexEcosystemCore::eco_id_key(id))
    )
  }
  j <- .api_get(
    con,
    paste0(
      "SELECT to_json(struct_pack(",
      paste0(q, " := ", q, collapse = ", "),
      "))::VARCHAR AS j ",
      "FROM works WHERE ",
      where,
      " LIMIT 1"
    )
  )$j
  if (!length(j)) {
    .api_abort(sprintf("Work `%s` is not in this corpus.", id), 404L)
  }
  j[[1]]
}

#' Run a query; a field the corpus lacks (DuckDB binder error) is a 400
#'
#' The registry checks only top-level columns; a struct field can still be
#' missing in corpora with an older or narrower schema.
#' @keywords internal
#' @noRd
.api_get <- function(con, sql, exec = FALSE) {
  run <- if (exec) DBI::dbExecute else DBI::dbGetQuery
  tryCatch(run(con, sql), error = function(e) {
    msg <- conditionMessage(e)
    if (!grepl("Binder Error", msg, fixed = TRUE)) {
      stop(e)
    }
    .api_abort(paste0(
      "A field of this query is not available in this corpus (",
      sub("\n.*", "", sub("^.*Binder Error: ", "", msg)),
      ")."
    ))
  })
}

#' Columns to return for `select` (comma-separated), checked
#' @keywords internal
#' @noRd
.api_select <- function(select, served) {
  if (is.null(select) || !nzchar(select)) {
    return(served)
  }
  sel <- trimws(strsplit(select, ",", fixed = TRUE)[[1]])
  bad <- setdiff(sel, served)
  if (length(bad)) {
    .api_abort(sprintf(
      "Unknown `select` field(s): %s.",
      paste(bad, collapse = ", ")
    ))
  }
  sel
}

#' Serialise a response list to JSON text
#' @keywords internal
#' @noRd
.api_json <- function(x, ...) {
  as.character(jsonlite::toJSON(
    x,
    auto_unbox = TRUE,
    null = "null",
    digits = NA,
    ...
  ))
}
