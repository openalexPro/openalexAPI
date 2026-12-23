#' Serve a corpus as an OpenAlex-compatible API
#'
#' Prepares the corpus (see [prepare_corpus()]) and serves it like the
#' OpenAlex API, so `openalexPro::pro_query(endpoint = "http://127.0.0.1:8000")`
#' and the download functions of openalexPro work against it unchanged:
#'
#' * `GET /works?filter=...&sort=...&per_page=...&cursor=...`, also with
#'   `group_by=` (up to three dimensions, nested as in OpenAlex;
#'   `:include_unknown` shows works without a value as the group `unknown`),
#'   or `group_bys=a,b` (each column counted on its own, as OpenAlex: one
#'   list of groups per column under `group_bys`)
#' * `GET /works/{id}` (any ID form, or a DOI)
#' * `GET /?oql=...` and `GET /?oqo=...`, `POST /` with `oqo` or `oql` and the
#'   view parameters `select`, `sort`, `per_page`, `page`, `cursor`
#' * `GET /links?filter=...`: the corpus's link table (`links/` next to
#'   `corpus`), shaped like OpenAlex's `/links`. Filters `origin`, `target`
#'   (any ID form, or a DOI), `link_type` (`part` or the full URL),
#'   `relation`, `origin_in_corpus`, `target_in_corpus`; `|` for any of
#'   several values, `!` to negate, `null` for missing. Unlike OpenAlex, no
#'   work needs to be named, and `group_by` takes `link_type`, `relation` or
#'   the `*_in_corpus` flags. Records are returned as stored, with all their
#'   columns (e.g. `relation`, which OpenAlex does not return)
#' * `POST /query`: forwarded to OpenAlex (translation)
#' * `GET /corpus`: what is served (filters, group_by columns) and the
#'   partition keys of the corpus folders with the number of works per value
#' * `/`: a web page for running queries in the browser (`/app`)
#'
#' Classic URLs and OQL are translated to OQO by OpenAlex's free `/query`
#' endpoint (the network is needed, no credits are spent); an OQO runs fully
#' offline. Requests are handled one at a time.
#'
#' @param corpus Directory with the corpus Parquet files.
#' @param port,host Where to serve. The default host is only reachable from
#'   this computer; another host makes the corpus (and translation with
#'   `api_key`) available to the network.
#' @param api_key OpenAlex API key for translation requests that bring none.
#'   Not needed: translation is free.
#' @param allowed_hosts Host names the server answers to (the `Host` header,
#'   without port); other requests get HTTP 403. This stops other web sites
#'   from reading a local server through DNS rebinding. The default, `NULL`,
#'   allows `127.0.0.1`, `localhost` and `::1` when `host` is one of them, and
#'   any name otherwise. Behind a reverse proxy or tunnel on the same machine,
#'   add the public name, e.g. `c("openalex.example.org", "127.0.0.1",
#'   "localhost")`. `"*"` allows any name.
#' @param download_limit Most works one download (`format=parquet`) may hold;
#'   a query with more is refused (HTTP 400) rather than cut short. `Inf`: no
#'   limit; `0`: downloads off. A download is written to a temporary file
#'   first, so it needs disk space and time on the server.
#' @param root The OpenAlex API used for translation.
#' @param block Block the R session while serving.
#' @param ... Passed to [prepare_corpus()].
#' @return The plumber2 api object, invisibly.
#' @export
serve_corpus <- function(
  corpus,
  port = 8000L,
  host = "127.0.0.1",
  api_key = NULL,
  root = "https://api.openalex.org",
  block = TRUE,
  allowed_hosts = NULL,
  download_limit = 100000,
  ...
) {
  if (
    !is.numeric(download_limit) ||
      length(download_limit) != 1L ||
      is.na(download_limit) ||
      download_limit < 0
  ) {
    stop(
      "`download_limit` must be a number >= 0 (Inf: no limit).",
      call. = FALSE
    )
  }
  loopback <- c("127.0.0.1", "localhost", "::1")
  allowed_hosts <- allowed_hosts %||% if (host %in% loopback) loopback else "*"
  if (!host %in% loopback) {
    warning(
      "`host = \"",
      host,
      "\"` makes the corpus reachable from the network.",
      call. = FALSE
    )
  }
  db <- prepare_corpus(corpus, ...)
  app <- .api_app(
    db,
    api_key = api_key,
    root = root,
    allowed_hosts = allowed_hosts,
    download_limit = download_limit
  )
  message(
    "Ready. Serving ",
    corpus,
    "\n  Web page: ",
    .api_url(host, port),
    "\n  API:      ",
    .api_url(host, port),
    "works"
  )
  plumber2::api_run(
    app,
    host = host,
    port = port,
    block = block,
    showcase = FALSE,
    silent = TRUE
  )
  invisible(app)
}

#' The address to open: all-interfaces hosts are reached on this computer
#' as 127.0.0.1 (in Docker, the published port is 127.0.0.1:8000 too)
#' @keywords internal
#' @noRd
.api_url <- function(host, port) {
  if (host %in% c("0.0.0.0", "::")) {
    host <- "127.0.0.1"
  }
  if (grepl(":", host, fixed = TRUE)) {
    host <- paste0("[", host, "]")
  }
  paste0("http://", host, ":", port, "/")
}

#' View parameters: not part of the query, not sent for translation
#' @keywords internal
#' @noRd
.api_view_params <- c(
  "select",
  "sort",
  "per_page",
  "page",
  "cursor",
  "format",
  "group_bys"
)

#' Never forwarded or used
#' @keywords internal
#' @noRd
.api_drop_params <- c("api_key", "mailto")

#' Build the plumber2 app for a prepared corpus database
#' @keywords internal
#' @noRd
.api_app <- function(
  db,
  api_key = NULL,
  root = "https://api.openalex.org",
  allowed_hosts = "*",
  download_limit = 100000
) {
  con <- .api_open(db)
  columns <- DBI::dbGetQuery(con, "DESCRIBE works")$column_name
  ctx <- list(
    con = con,
    db = db,
    columns = columns,
    available = .api_available(con, columns),
    served = .api_served_columns(con),
    links_served = grepv(
      "^oaapi_",
      DBI::dbGetQuery(con, "DESCRIBE links")$column_name,
      invert = TRUE
    ),
    root = root,
    api_key = api_key,
    corpus = DBI::dbGetQuery(con, "SELECT corpus FROM oaapi_meta")$corpus,
    download_limit = download_limit,
    download_dir = tempfile("oaapi-downloads-")
  )
  dir.create(ctx$download_dir)
  raw <- list("application/json" = function(x) x)
  json_ok <- function(response, json, status = 200L) {
    if (is.list(json) && !is.null(json$file)) {
      # a download (format=parquet): the file, streamed, not serialized
      response$status <- 200L
      response$file <- json$file
      response$type <- "application/vnd.apache.parquet"
      response$as_download(json$name)
      return(plumber2::Break)
    }
    response$status <- status
    json
  }
  # Every handler: an oaapi_error becomes its status with OpenAlex's body or
  # {error, message}; anything else a 500 whose details go to the server log
  # only (they hold SQL and paths)
  guard <- function(fn) {
    force(fn)
    function(request, response, ...) {
      tryCatch(
        {
          .api_check_host(request, allowed_hosts)
          fn(request, response, ...)
        },
        error = function(e) {
          own <- inherits(e, "oaapi_error")
          status <- if (own) e$status else 500L
          if (!own) {
            message("openalexAPI: internal error: ", conditionMessage(e))
          }
          body <- if (own && !is.null(e$body)) {
            e$body
          } else {
            .api_json(list(
              error = if (status >= 500L) "Internal error" else "Invalid query",
              message = if (own) {
                conditionMessage(e)
              } else {
                "The server could not answer this request."
              }
            ))
          }
          json_ok(response, body, status)
        }
      )
    }
  }
  key_of <- function(request) {
    h <- request$get_header("authorization")
    if (length(h) && grepl("^Bearer ", h)) {
      sub("^Bearer ", "", h)
    } else {
      ctx$api_key
    }
  }
  query_of <- function(request) {
    # form encoding: `+` is a space (a literal plus arrives as %2B)
    qs <- gsub("+", "%20", request$querystring, fixed = TRUE)
    q <- httr2::url_parse(paste0("http://x/", qs))$query %||% list()
    q[setdiff(names(q), .api_drop_params)]
  }
  body_of <- function(request) {
    raw_body <- request$body_raw
    if (!length(raw_body)) {
      return(list())
    }
    tryCatch(
      jsonlite::fromJSON(rawToChar(raw_body), simplifyVector = FALSE),
      error = function(e) .api_abort("The request body is not valid JSON.")
    )
  }
  run <- function(request, response, query, view) {
    # query: list with one of oqo (list or JSON text), oql, oxurl
    if (!is.null(query$oqo)) {
      oqo <- if (is.character(query$oqo)) {
        tryCatch(
          jsonlite::fromJSON(query$oqo, simplifyVector = FALSE),
          error = function(e) .api_abort("`oqo` is not valid JSON.")
        )
      } else {
        query$oqo
      }
      oql <- NULL
    } else {
      tr <- .api_translate(query, ctx$root, key_of(request))
      oqo <- tr$oqo
      oql <- tr$oql_oneline
    }
    json_ok(response, .api_execute(ctx, oqo, view, oql))
  }

  app <- plumber2::api() |>
    plumber2::api_get(
      "/works",
      guard(function(request, response, ...) {
        q <- query_of(request)
        view <- q[intersect(names(q), .api_view_params)]
        rest <- q[setdiff(names(q), .api_view_params)]
        # OpenAlex's translator refuses `:include_unknown`: taken out, kept as view
        if (
          !is.null(rest$group_by) && grepl(":include_unknown$", rest$group_by)
        ) {
          rest$group_by <- sub(":include_unknown$", "", rest$group_by)
          view$include_unknown <- TRUE
        }
        if (!length(rest)) {
          return(json_ok(
            response,
            .api_execute(ctx, list(get_rows = "works"), view)
          ))
        }
        oxurl <- paste0(
          "/works?",
          paste(
            paste0(
              names(rest),
              "=",
              vapply(rest, utils::URLencode, "", reserved = TRUE)
            ),
            collapse = "&"
          )
        )
        run(request, response, list(oxurl = oxurl), view)
      }),
      serializers = raw
    ) |>
    # any ID form, also an unencoded URL with slashes (https://doi.org/10.x/y)
    plumber2::api_get(
      "/works/*",
      guard(function(request, response, ...) {
        id <- utils::URLdecode(sub("^/works/", "", request$path))
        json_ok(response, .api_single(ctx, id, query_of(request)$select))
      }),
      serializers = raw
    ) |>
    plumber2::api_get(
      "/links",
      guard(function(request, response, ...) {
        json_ok(response, .api_links(ctx, query_of(request)))
      }),
      serializers = raw
    ) |>
    plumber2::api_get(
      "/corpus",
      guard(function(request, response, ...) {
        reg <- .api_registry_works(ctx$con)
        ok <- names(reg) %in% ctx$available
        json_ok(
          response,
          .api_json(list(
            corpus = ctx$corpus,
            works = DBI::dbGetQuery(
              ctx$con,
              "SELECT count(*) AS n FROM works"
            )$n,
            columns = ctx$served,
            links = DBI::dbGetQuery(
              ctx$con,
              "SELECT count(*) AS n FROM links"
            )$n,
            partitions = .api_partitions(ctx$con),
            fulltext = I(.api_fulltext_columns(DBI::dbGetQuery(
              ctx$con,
              "DESCRIBE works"
            ))),
            # most works a download (format=parquet) may hold; null: no limit
            download_limit = if (is.finite(ctx$download_limit)) {
              ctx$download_limit
            },
            filters = sort(names(reg)[ok]),
            # what each filter takes, for the page's query builder
            kinds = lapply(reg[ok], function(e) e$kind %||% "text"),
            filters_unavailable = sort(names(reg)[!ok]),
            group_by = intersect(
              names(.api_groups_works(ctx$con)),
              names(reg)[ok]
            ),
            # columns to sort by (from_/to_ dates are filters on a column)
            sort = I(sort(names(reg)[
              ok &
                !vapply(reg, function(e) is.null(e$sort), TRUE) &
                !grepl("^(from|to)_", names(reg))
            ]))
          ))
        )
      }),
      serializers = raw
    ) |>
    plumber2::api_get(
      "/",
      guard(function(request, response, ...) {
        q <- query_of(request)
        view <- q[intersect(names(q), .api_view_params)]
        if (is.null(q$oql) && is.null(q$oqo)) {
          # the web page; `/` itself stays JSON-only for API clients
          response$status <- 302L
          response$set_header("Location", "/app")
          return("")
        }
        run(request, response, q[intersect(names(q), c("oql", "oqo"))], view)
      }),
      serializers = raw
    ) |>
    plumber2::api_post(
      "/",
      guard(function(request, response, ...) {
        b <- body_of(request)
        if (sum(c("oql", "oqo") %in% names(b)) != 1L) {
          .api_abort("The body needs exactly one of `oql`, `oqo`.")
        }
        view <- b[intersect(names(b), .api_view_params)]
        run(request, response, b[intersect(names(b), c("oql", "oqo"))], view)
      }),
      serializers = raw
    ) |>
    plumber2::api_post(
      "/query",
      guard(function(request, response, ...) {
        fwd <- .api_forward_query(body_of(request), ctx$root, key_of(request))
        json_ok(response, fwd$body, fwd$status)
      }),
      serializers = raw
    )
  # the web page; never an empty path, which could serve the working directory
  www <- system.file("www", package = "openalexAPI")
  if (nzchar(www) && file.exists(file.path(www, "index.html"))) {
    app <- .api_add_page(app, www, guard)
  } else {
    message(
      "openalexAPI's web page (inst/www) was not found; serving the API only."
    )
  }
  app
}

#' The web page: `/app` (from `index.html`), its files under `/assets/`
#'
#' The links to the files carry a stamp of their content (`?v=`), and `/app`
#' is not cached, so a browser loads new files after an upgrade instead of
#' running a cached old `app.js` next to a new `query.js`. The files are read
#' once and served from memory on one route each: a folder route
#' (`plumber2::api_assets()`, routr 2.0.0) follows `../` out of the folder.
#' `guard`: the host check and error handling of the API routes.
#' @keywords internal
#' @noRd
.api_add_page <- function(app, www, guard = function(fn) fn) {
  types <- c(
    "style.css" = "text/css",
    "query.js" = "text/javascript",
    "app.js" = "text/javascript"
  )
  read <- function(f) {
    readLines(file.path(www, f), warn = FALSE, encoding = "UTF-8")
  }
  stamp <- substr(.api_md5(unlist(lapply(names(types), read))), 1, 10)
  html <- gsub(
    "{{v}}",
    stamp,
    paste(read("index.html"), collapse = "\n"),
    fixed = TRUE
  )
  csp <- paste(
    "default-src 'self'; frame-ancestors 'none'; base-uri 'none';",
    "form-action 'self'"
  )
  app <- plumber2::api_get(
    app,
    "/app",
    guard(function(request, response, ...) {
      response$status <- 200L
      response$set_header("Cache-Control", "no-cache")
      response$set_header("Content-Security-Policy", csp)
      response$set_header("X-Content-Type-Options", "nosniff")
      html
    }),
    serializers = list("text/html" = function(x) x)
  )
  for (f in names(types)) {
    app <- local({
      body <- paste(read(f), collapse = "\n")
      plumber2::api_get(
        app,
        paste0("/assets/", f),
        guard(function(request, response, ...) {
          response$status <- 200L
          response$set_header("Cache-Control", "max-age=86400")
          response$set_header("X-Content-Type-Options", "nosniff")
          body
        }),
        serializers = stats::setNames(list(function(x) x), types[[f]])
      )
    })
  }
  app
}

#' Refuse a request whose `Host` is not allowed (HTTP 403)
#'
#' `allowed`: host names, or `"*"` for any. A request without a `Host`
#' header (HTTP/1.0) passes: a browser always sends one.
#' @keywords internal
#' @noRd
.api_check_host <- function(request, allowed) {
  if ("*" %in% allowed) {
    return(invisible())
  }
  h <- request$get_header("host")
  if (!length(h) || !nzchar(h)) {
    return(invisible())
  }
  name <- tolower(gsub("^\\[|\\]$", "", sub(":[0-9]+$", "", h)))
  if (!name %in% tolower(allowed)) {
    .api_abort(
      sprintf(
        "Host `%s` is not allowed. To serve under this name, start the server with `serve_corpus(allowed_hosts = c(\"%s\", ...))`.",
        name,
        name
      ),
      403L
    )
  }
  invisible()
}
