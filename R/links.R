# `/links`: the corpus's link table (STANDARD.md §7), shaped like OpenAlex's
# `/links`. OpenAlex's translator does not know these filters, so they are
# parsed here: `key:value` pairs joined by `,`, values joined by `|` (any of
# them), `!` negates, `null` means "missing".

#' Columns `/links` filters on, and those it groups by
#' @keywords internal
#' @noRd
.api_links_filters <- c(
  "origin",
  "target",
  "link_type",
  "relation",
  "origin_in_corpus",
  "target_in_corpus"
)

#' @keywords internal
#' @noRd
.api_links_groups <- c(
  "link_type",
  "relation",
  "origin_in_corpus",
  "target_in_corpus"
)

#' A `link_type` value as the OpenAlex URL (`part` or the full URL)
#' @keywords internal
#' @noRd
.api_link_type <- function(x) {
  ifelse(
    grepl("^https?://", x),
    x,
    paste0("https://openalex.org/link-types/", x)
  )
}

#' The WHERE clause of a `/links` `filter=` value
#'
#' ponytail: values are split on `,` and `|`, so a value containing either
#' (rare in IDs and DOIs) cannot be filtered on; quote-aware splitting if needed.
#' @keywords internal
#' @noRd
.api_links_where <- function(con, filter) {
  if (is.null(filter) || !nzchar(filter)) {
    return("true")
  }
  conds <- vapply(
    strsplit(filter, ",", fixed = TRUE)[[1]],
    function(p) {
      if (!grepl(":", p, fixed = TRUE)) {
        .api_abort(sprintf("Filter `%s` needs the form `key:value`.", p))
      }
      key <- sub(":.*$", "", p)
      value <- sub("^[^:]*:", "", p)
      if (!key %in% .api_links_filters) {
        .api_abort(sprintf(
          "/links has no filter `%s`. Use one of: %s.",
          key,
          paste(.api_links_filters, collapse = ", ")
        ))
      }
      neg <- startsWith(value, "!")
      vals <- strsplit(sub("^!", "", value), "|", fixed = TRUE)[[1]]
      if (!length(vals) || any(!nzchar(vals))) {
        .api_abort(sprintf("Filter `%s` has an empty value.", p))
      }
      is_null <- tolower(vals) == "null"
      vals <- vals[!is_null]
      col <- switch(
        key,
        origin = "oaapi_origin",
        target = "oaapi_target",
        relation = "lower(relation)",
        key
      )
      if (key %in% c("origin", "target")) {
        vals <- .api_link_key(vals)
      }
      if (key == "link_type") {
        vals <- .api_link_type(vals)
      }
      if (key == "relation") {
        vals <- tolower(vals)
      }
      if (endsWith(key, "_in_corpus")) {
        if (!all(tolower(vals) %in% c("true", "false"))) {
          .api_abort(sprintf("Filter `%s` takes true, false or null.", key))
        }
        vals <- toupper(vals)
        lit <- vals
      } else {
        lit <- DBI::dbQuoteLiteral(con, vals)
      }
      parts <- c(
        if (length(vals)) {
          paste0(col, " IN (", paste(lit, collapse = ", "), ")")
        },
        if (any(is_null)) paste(sub("^lower\\((.*)\\)$", "\\1", col), "IS NULL")
      )
      cond <- paste0("(", paste(parts, collapse = " OR "), ")")
      # as for works: a negated filter matches links where the value is missing
      if (neg) paste0("NOT coalesce(", cond, ", false)") else cond
    },
    ""
  )
  paste(conds, collapse = " AND ")
}

#' Answer `GET /links`: records, or groups with `group_by`
#'
#' @param ctx The server context.
#' @param q The query parameters (list).
#' @return A JSON string.
#' @keywords internal
#' @noRd
.api_links <- function(ctx, q) {
  t0 <- Sys.time()
  con <- ctx$con
  bad <- setdiff(names(q), c("filter", "group_by", .api_view_params))
  if (length(bad)) {
    .api_abort(sprintf(
      "/links does not take `%s`.",
      paste(bad, collapse = "`, `")
    ))
  }
  where <- .api_links_where(con, q$filter)
  ms <- function() round(as.numeric(Sys.time() - t0, units = "secs") * 1000)
  count <- DBI::dbGetQuery(
    con,
    paste("SELECT count(*) AS n FROM links WHERE", where)
  )$n

  if (!is.null(q$group_by)) {
    g <- sub(":include_unknown$", "", q$group_by) # missing values always show as `unknown`
    if (!g %in% .api_links_groups) {
      .api_abort(sprintf(
        "/links cannot group by `%s`. Use one of: %s.",
        g,
        paste(.api_links_groups, collapse = ", ")
      ))
    }
    per_page <- .api_int(q$per_page, "per_page", 200L, max = 200L)
    offset <- .api_offset(q, per_page)
    order <- if (!is.null(q$sort)) {
      vapply(
        .api_parse_sort(q$sort),
        function(s) {
          if (
            !s$column_id %in% c("key", "count") ||
              !tolower(s$direction) %in% c("asc", "desc")
          ) {
            .api_abort("Groups sort by `key` or `count`, `asc` or `desc`.")
          }
          paste(if (s$column_id == "key") "k" else "n", toupper(s$direction))
        },
        ""
      )
    } else {
      "n DESC"
    }
    rows <- DBI::dbGetQuery(
      con,
      paste0(
        "SELECT coalesce(CAST(",
        g,
        " AS VARCHAR), 'unknown') AS k, count(*) AS n FROM links ",
        "WHERE ",
        where,
        " GROUP BY ALL ORDER BY ",
        paste(c(order, "k ASC"), collapse = ", "),
        " LIMIT ",
        per_page,
        " OFFSET ",
        offset
      )
    )
    n_groups <- DBI::dbGetQuery(
      con,
      paste0(
        "SELECT count(DISTINCT coalesce(CAST(",
        g,
        " AS VARCHAR), 'unknown')) AS n FROM links ",
        "WHERE ",
        where
      )
    )$n
    groups <- data.frame(
      key = rows$k,
      key_display_name = sub("^.*/", "", rows$k),
      count = as.integer(rows$n)
    )
    meta <- list(
      count = count,
      db_response_time_ms = ms(),
      page = if (is.null(q$cursor)) offset %/% per_page + 1L,
      per_page = per_page,
      next_cursor = if (!is.null(q$cursor) && offset + per_page < n_groups) {
        jsonlite::base64_enc(as.character(offset + per_page))
      },
      groups_count = nrow(groups)
    )
    return(paste0(
      '{"meta":',
      .api_json(meta),
      ',"group_by":',
      if (nrow(groups)) .api_json(groups, na = "null") else "[]",
      '}'
    ))
  }

  per_page <- .api_int(q$per_page, "per_page", 25L, max = 200L)
  offset <- .api_offset(q, per_page)
  order <- if (!is.null(q$sort)) {
    vapply(
      .api_parse_sort(q$sort),
      function(s) {
        if (
          !s$column_id %in% .api_links_filters ||
            !tolower(s$direction) %in% c("asc", "desc")
        ) {
          .api_abort(sprintf(
            "/links sorts by %s, `asc` or `desc`.",
            paste(.api_links_filters, collapse = ", ")
          ))
        }
        paste(
          DBI::dbQuoteIdentifier(con, s$column_id),
          toupper(s$direction),
          "NULLS LAST"
        )
      },
      ""
    )
  }
  order <- c(order, "origin", "target", "link_type", "relation") # stable paging
  cols <- DBI::dbQuoteIdentifier(con, .api_select(q$select, ctx$links_served))
  rows <- DBI::dbGetQuery(
    con,
    paste0(
      "SELECT to_json(struct_pack(",
      paste0(cols, " := ", cols, collapse = ", "),
      "))::VARCHAR AS j ",
      "FROM links WHERE ",
      where,
      " ORDER BY ",
      paste(order, collapse = ", "),
      " LIMIT ",
      per_page,
      " OFFSET ",
      offset
    )
  )$j
  meta <- list(
    count = count,
    db_response_time_ms = ms(),
    page = if (is.null(q$cursor)) offset %/% per_page + 1L,
    per_page = per_page,
    next_cursor = if (!is.null(q$cursor) && offset + per_page < count) {
      jsonlite::base64_enc(as.character(offset + per_page))
    },
    groups_count = NULL
  )
  paste0(
    '{"meta":',
    .api_json(meta),
    ',"results":[',
    paste(rows, collapse = ","),
    ']}'
  )
}
