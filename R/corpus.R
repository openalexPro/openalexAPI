#' Prepare a Parquet corpus for serving
#'
#' Reads all Parquet files below `corpus` into one DuckDB database file: one
#' row per work (duplicates across partitions removed), with helper columns
#' for ID and DOI matching and the abstract as text. The Hive partition keys
#' of the folders (`query=a/`, `year=2020/`, any key and depth) are kept per
#' work, with all values of a work that is in several partitions; they are
#' listed by the `/corpus` route, not served as fields of the works. The database is cached
#' and reused while the corpus files are unchanged (same paths, sizes and
#' modification times). When a new database is built, the databases of
#' earlier states of the same corpus in `cache_dir` are deleted.
#'
#' The corpus can come from `openalexPro::pro_request_parquet()` (keeps
#' `abstract_inverted_index` and adds `abstract`), from the JSONL path (only
#' `abstract`), from a snapshot extraction, or from any source with the
#' OpenAlex works schema.
#'
#' The link table of the ecosystem standard, `links/` next to `corpus` (all
#' `*.parquet` below it), is read into a second table and served by `/links`.
#' Without it, `/links` has no rows.
#'
#' @param corpus Directory with the corpus Parquet files (searched
#'   recursively).
#' @param rebuild Rebuild the database even if a cached one exists.
#' @param cache_dir Where the database files are kept. Defaults to an `API`
#'   folder next to `corpus`, i.e. in the project folder (as in openalexPro),
#'   so the database stays with the corpus it was built from.
#' @param verbose Report each step of a build with the time and the time
#'   elapsed since the build started (a large corpus takes minutes to hours),
#'   and why a cached database is not reused. `FALSE` builds silently.
#' @return The path of the DuckDB database file, invisibly.
#' @export
prepare_corpus <- function(
  corpus,
  rebuild = FALSE,
  cache_dir = file.path(dirname(corpus), "API"),
  verbose = TRUE
) {
  if (!isTRUE(verbose)) {
    return(suppressMessages(prepare_corpus(corpus, rebuild, cache_dir)))
  }
  corpus <- normalizePath(corpus, mustWork = TRUE)
  files <- list.files(
    corpus,
    "\\.parquet$",
    recursive = TRUE,
    full.names = TRUE
  )
  if (!length(files)) {
    stop("No Parquet files found in `", corpus, "`.", call. = FALSE)
  }
  links <- .api_links_files(corpus)
  info <- file.info(c(files, links))
  key <- .api_md5(c(
    .api_build_version,
    corpus,
    # whole seconds: image layers and some file systems drop the fraction
    paste(c(files, links), info$size, floor(as.numeric(info$mtime)))
  ))
  # one prefix per corpus, so the databases of older states can be found and removed
  prefix <- paste0("oaapi_", substr(.api_md5(corpus), 1, 8), "_")
  db <- file.path(cache_dir, paste0(prefix, key, ".duckdb"))
  if (file.exists(db) && !isTRUE(rebuild)) {
    message("Using the cached database ", db)
    return(invisible(db))
  }
  dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE)
  old_pattern <- paste0("^", prefix, "[0-9a-f]{32}\\.duckdb(\\.wal)?$")
  stale <- setdiff(
    list.files(cache_dir, old_pattern, full.names = TRUE),
    c(db, paste0(db, ".wal"))
  )
  message(
    "Building the database for ",
    corpus,
    " (",
    length(files),
    " Parquet files, ",
    .api_size(sum(info$size[seq_along(files)])),
    "): ",
    if (isTRUE(rebuild) && file.exists(db)) {
      "rebuild = TRUE"
    } else if (length(stale)) {
      paste0(
        "the corpus files or the database layout of openalexAPI changed; ",
        "the old database (",
        .api_size(sum(file.size(stale))),
        ") is removed when the new one is done"
      )
    } else {
      "no cached database yet"
    },
    ".\nA large corpus takes minutes to hours; written to ",
    db,
    ".part"
  )
  .api_log$t0 <- Sys.time()
  on.exit(.api_log$t0 <- NULL, add = TRUE)
  tmp <- paste0(db, ".part")
  unlink(c(tmp, paste0(tmp, ".wal")))
  con <- .api_con(tmp)
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  .api_build(con, files, corpus)
  .api_step("links table (", length(links), " files)")
  .api_build_links(con, links)
  DBI::dbExecute(
    con,
    "CREATE TABLE oaapi_meta (corpus VARCHAR, built TIMESTAMP)"
  )
  DBI::dbExecute(
    con,
    paste0(
      "INSERT INTO oaapi_meta VALUES (",
      DBI::dbQuoteLiteral(con, corpus),
      ", now())"
    )
  )
  n <- DBI::dbGetQuery(con, "SELECT count(*) AS n FROM works")$n
  DBI::dbDisconnect(con, shutdown = TRUE)
  file.rename(tmp, db)
  .api_step(
    "done: ",
    format(n, big.mark = ","),
    " works, ",
    .api_size(file.size(db)),
    ", ",
    db
  )
  .api_log$t0 <- NULL
  on.exit()
  old <- list.files(cache_dir, old_pattern, full.names = TRUE)
  old <- setdiff(old, c(db, paste0(db, ".wal")))
  if (length(old)) {
    message(
      "Removed the old database ",
      paste(basename(old), collapse = ", "),
      " (",
      .api_size(sum(file.size(old))),
      ")"
    )
  }
  unlink(old)
  invisible(db)
}

#' Build progress: `t0` is the start of the current build, NULL otherwise
#' @keywords internal
#' @noRd
.api_log <- new.env(parent = emptyenv())

#' Report a build step: `[HH:MM:SS +elapsed] text` (only during a build)
#' @keywords internal
#' @noRd
.api_step <- function(...) {
  if (is.null(.api_log$t0)) {
    return(invisible())
  }
  s <- as.numeric(Sys.time() - .api_log$t0, units = "secs")
  message(sprintf(
    "[%s +%s] %s",
    format(Sys.time(), "%H:%M:%S"),
    .api_duration(s),
    paste0(...)
  ))
}

#' Seconds as `12s`, `2m 10s` or `1h 05m`
#' @keywords internal
#' @noRd
.api_duration <- function(s) {
  s <- round(s)
  if (s < 60) {
    paste0(s, "s")
  } else if (s < 3600) {
    sprintf("%dm %02ds", s %/% 60, s %% 60)
  } else {
    sprintf("%dh %02dm", s %/% 3600, (s %% 3600) %/% 60)
  }
}

#' Bytes as `17.9 GB`
#' @keywords internal
#' @noRd
.api_size <- function(bytes) {
  format(
    structure(bytes, class = "object_size"),
    units = "auto",
    standard = "SI",
    digits = 1
  )
}

#' Version of the database layout; part of the cache key, so a cache built by
#' a version with another layout is rebuilt. Bump it when `.api_build()` changes.
#' @keywords internal
#' @noRd
.api_build_version <- "12"

#' Columns added by openalexPro or a query, not OpenAlex fields: never served
#' @keywords internal
#' @noRd
.api_not_served <- c("page", "citation", "abstract", "relevance_score")

#' Build the `works` table from the Parquet files
#' @keywords internal
#' @noRd
.api_build <- function(con, files, corpus) {
  .api_step("reading the schemas of ", length(files), " files")
  wf <- .api_works_files(con, files)
  files <- wf$files
  src <- paste0(
    "read_parquet(",
    openalexEcosystemCore::eco_sql_list(files, paths = TRUE),
    ", union_by_name = true, hive_partitioning = false)"
  )
  desc <- DBI::dbGetQuery(con, paste("DESCRIBE SELECT * FROM", src))
  cols <- desc$column_name
  .api_report_merged_types(wf$types)
  casts <- .api_restore_types(con, src, desc)
  if (!"id" %in% cols) {
    stop("The corpus has no `id` column.", call. = FALSE)
  }
  has <- function(x) x %in% cols
  # full texts: text columns `<prefix>_fulltext` (STANDARD.md S5, e.g.
  # `policy_fulltext`), searched by `fulltext.search` as in OpenAlex
  ft <- .api_fulltext_columns(desc)
  fulltext <- if (length(ft)) {
    paste0(
      "nullif(concat_ws(' ', ",
      paste(DBI::dbQuoteIdentifier(con, ft), collapse = ", "),
      "), '')"
    )
  } else {
    "NULL::VARCHAR"
  }
  # keywords (OpenAlex's {id, display_name, score} list, or plain strings),
  # searched by title_abstract_keywords.search (OQL "about")
  kw_type <- desc$column_type[desc$column_name == "keywords"]
  keywords <- if (!length(kw_type) || !grepl("\\[\\]$", kw_type)) {
    "NULL::VARCHAR"
  } else if (grepl("display_name", kw_type)) {
    "nullif(array_to_string(list_transform(keywords, lambda k: k.display_name), ' '), '')"
  } else if (kw_type == "VARCHAR[]") {
    "nullif(array_to_string(keywords, ' '), '')"
  } else {
    "NULL::VARCHAR"
  }
  # row order is irrelevant (every sort ends on id); lets DuckDB stream the
  # build instead of holding it in memory
  DBI::dbExecute(con, "SET preserve_insertion_order = false")
  .api_step("checking for works in several files")
  # the window function keeps whole rows in memory (9.6 million snapshot works
  # ran out of 29 GB), so deduplicate only when there are duplicates
  dups <- DBI::dbGetQuery(
    con,
    paste(
      "SELECT count(*) - count(DISTINCT id_key(id)) AS n FROM",
      src,
      "WHERE id IS NOT NULL"
    )
  )$n >
    0
  # the snapshot stores the inverted index as a JSON string (cast in `casts`)
  aii_text <- has("abstract_inverted_index") &&
    !grepl(
      "^MAP\\(",
      desc$column_type[desc$column_name == "abstract_inverted_index"]
    )
  abstract_text <- if (has("abstract")) {
    "abstract"
  } else if (aii_text) {
    gsub(
      "abstract_inverted_index",
      .api_aii_cast,
      .api_abstract_sql,
      fixed = TRUE
    )
  } else if (has("abstract_inverted_index")) {
    .api_abstract_sql
  } else {
    "NULL"
  }
  # publishers (host organization lineage) with their names, for group_by
  pl <- desc$column_type[desc$column_name == "primary_location"]
  lin <- "primary_location.source.host_organization_lineage"
  publishers <- if (
    length(pl) && grepl("host_organization_lineage_names", pl, fixed = TRUE)
  ) {
    paste0(
      "list_transform(generate_series(1, coalesce(len(",
      lin,
      "), 0)), lambda i: ",
      "{'id': ",
      lin,
      "[i], 'name': primary_location.source.host_organization_lineage_names[i]})"
    )
  } else if (
    length(pl) && grepl("host_organization_lineage", pl, fixed = TRUE)
  ) {
    paste0(
      "list_transform(",
      lin,
      ", lambda x: {'id': x, 'name': NULL::VARCHAR})"
    )
  } else {
    "NULL::STRUCT(id VARCHAR, name VARCHAR)[]"
  }
  .api_step(
    "works table",
    if (dups) " (removing works that are in several files)"
  )
  DBI::dbExecute(
    con,
    paste0(
      "CREATE TABLE works AS SELECT * ",
      casts,
      ", ",
      publishers,
      " AS oaapi_publishers, ",
      "id_key(id) AS oaapi_id, ",
      if (has("doi")) "doi_key(doi)" else "NULL::VARCHAR",
      " AS oaapi_doi, ",
      if (has("referenced_works")) {
        "list_transform(referenced_works, lambda x: id_key(x))"
      } else {
        "NULL::VARCHAR[]"
      },
      " AS oaapi_refs, ",
      abstract_text,
      " AS oaapi_abstract, ",
      fulltext,
      " AS oaapi_fulltext, ",
      keywords,
      " AS oaapi_keywords, ",
      if (has("title")) {
        "title"
      } else if (has("display_name")) {
        "display_name"
      } else {
        "NULL::VARCHAR"
      },
      " AS oaapi_title ",
      "FROM ",
      src,
      " WHERE id IS NOT NULL ",
      if (dups) {
        "QUALIFY row_number() OVER (PARTITION BY id_key(id) ORDER BY id) = 1"
      }
    )
  )
  if (!has("abstract_inverted_index")) {
    .api_step("abstract_inverted_index from the abstracts")
    .api_add_inverted_index(con)
  }
  if (aii_text) {
    .api_step("abstract_inverted_index: merging repeated words")
    .api_merge_duplicate_keys(con, src)
  }
  .api_step("partition keys")
  .api_add_partitions(con, files, corpus)
  .api_add_fts(con)
  invisible(con)
}

#' The link table's files: `*.parquet` below `links/` next to the corpus
#' @keywords internal
#' @noRd
.api_links_files <- function(corpus) {
  list.files(
    file.path(dirname(corpus), "links"),
    "\\.parquet$",
    recursive = TRUE,
    full.names = TRUE
  )
}

#' Build the `links` table: all link rows (repeats across partitions removed),
#' plus `oaapi_origin` / `oaapi_target` for matching ends in any form
#'
#' Missing standard columns are added as NULL, so every route can rely on
#' them; extra columns (e.g. `zenodo_relation_declared`) are served as stored.
#' @keywords internal
#' @noRd
.api_build_links <- function(con, files) {
  cols_std <- openalexEcosystemCore::standard_link_columns()
  std <- paste0("NULL::", cols_std, " AS ", names(cols_std))
  if (!length(files)) {
    DBI::dbExecute(
      con,
      paste(
        "CREATE TABLE links AS SELECT",
        paste(std, collapse = ", "),
        "WHERE false"
      )
    )
  } else {
    src <- paste0(
      "read_parquet(",
      openalexEcosystemCore::eco_sql_list(files, paths = TRUE),
      ", union_by_name = true, hive_partitioning = false)"
    )
    cols <- DBI::dbGetQuery(
      con,
      paste("DESCRIBE SELECT * FROM", src)
    )$column_name
    add <- std[!names(cols_std) %in% cols]
    DBI::dbExecute(
      con,
      paste0(
        "CREATE TABLE links AS SELECT DISTINCT *",
        if (length(add)) paste0(", ", add, collapse = ""),
        " FROM ",
        src
      )
    )
  }
  DBI::dbExecute(
    con,
    paste(
      "ALTER TABLE links ADD COLUMN oaapi_origin VARCHAR;",
      "ALTER TABLE links ADD COLUMN oaapi_target VARCHAR;",
      "UPDATE links SET oaapi_origin = link_key(origin), oaapi_target = link_key(target)"
    )
  )
  invisible(con)
}

#' Hive partition keys of each file: `key=value` folders below `corpus`
#'
#' Any key at any depth; values are URL-decoded as in Hive. A data frame
#' `file, key, value` (no rows when the corpus has no partition folders).
#' @keywords internal
#' @noRd
.api_partition_keys <- function(files, corpus) {
  rel <- substring(dirname(files), nchar(corpus) + 2L)
  parts <- strsplit(rel, "/", fixed = TRUE)
  out <- lapply(seq_along(files), function(i) {
    kv <- grepv("^[^=]+=", parts[[i]])
    data.frame(
      file = rep(files[[i]], length(kv)),
      key = sub("=.*$", "", kv),
      value = vapply(sub("^[^=]+=", "", kv), utils::URLdecode, "")
    )
  })
  out <- do.call(rbind, out)
  rownames(out) <- NULL
  out
}

#' `oaapi_partitions`: per work, a MAP of partition key to all its values (L5a)
#'
#' Read from the folder names, not with DuckDB's `hive_partitioning`, which
#' refuses files with different keys or depths (L5c). A key missing in a
#' file's path is missing in the MAP. NULL when the corpus has no partitions.
#' @keywords internal
#' @noRd
.api_add_partitions <- function(con, files, corpus) {
  DBI::dbExecute(
    con,
    "ALTER TABLE works ADD COLUMN oaapi_partitions MAP(VARCHAR, VARCHAR[])"
  )
  pk <- .api_partition_keys(files, corpus)
  if (!nrow(pk)) {
    return(invisible(con))
  }
  # read_parquet() gets the paths with `/` (eco_sql_list(paths = TRUE)), so its
  # `filename` has `/` too, also on Windows: join on the same form
  pk$file <- gsub("\\", "/", pk$file, fixed = TRUE)
  DBI::dbWriteTable(con, "oaapi_pk", pk, temporary = TRUE)
  on.exit(DBI::dbExecute(con, "DROP TABLE IF EXISTS oaapi_pk"), add = TRUE)
  # ponytail: groups all (id, key, value) rows in one aggregate; fine for project corpora
  DBI::dbExecute(
    con,
    paste0(
      "UPDATE works SET oaapi_partitions = p.m FROM (",
      "  SELECT i, map_from_entries(list({key: key, value: v} ORDER BY key)) AS m FROM (",
      "    SELECT id_key(f.id) AS i, pk.key, list(DISTINCT pk.value ORDER BY pk.value) AS v",
      "    FROM read_parquet(",
      openalexEcosystemCore::eco_sql_list(unique(pk$file), paths = TRUE),
      "      , union_by_name = true, hive_partitioning = false, filename = 'oaapi_file') f",
      "    JOIN oaapi_pk pk ON pk.file = f.oaapi_file WHERE f.id IS NOT NULL",
      "    GROUP BY ALL) GROUP BY i",
      ") p WHERE works.oaapi_id = p.i"
    )
  )
  invisible(con)
}

#' Partition keys with the number of works per value, for `/corpus`
#' @keywords internal
#' @noRd
.api_partitions <- function(con) {
  d <- DBI::dbGetQuery(
    con,
    paste(
      "SELECT key, value, count(*) AS n FROM (SELECT e.key AS key, unnest(e.value) AS value",
      "FROM (SELECT unnest(map_entries(oaapi_partitions)) AS e FROM works))",
      "GROUP BY ALL ORDER BY key, value"
    )
  )
  if (!nrow(d)) {
    return(stats::setNames(list(), character()))
  }
  lapply(split(d, d$key), function(x) as.list(stats::setNames(x$n, x$value)))
}

#' Full-text columns of a corpus: text columns named `<prefix>_fulltext`
#'
#' `desc`: `DESCRIBE` output (`column_name`, `column_type`).
#' @keywords internal
#' @noRd
.api_fulltext_columns <- function(desc) {
  desc$column_name[
    grepl("^[a-z0-9]+_fulltext$", desc$column_name) &
      desc$column_name != "oaapi_fulltext" &
      desc$column_type == "VARCHAR"
  ]
}

#' Full-text indexes over title, abstract and full text, BM25
#'
#' Two copies: `oaapi_docs_stem` (Porter stemmer, English stop words) serves
#' the `*.search` columns, `oaapi_docs_exact` (no stemming, no stop words)
#' the `*.search.exact` columns, as OpenAlex's `search` / `search.exact`.
#' Each index is a table; DuckDB keeps one index per table.
#' @keywords internal
#' @noRd
.api_add_fts <- function(con) {
  for (kind in c("stem", "exact")) {
    .api_step(
      "full-text index (",
      if (kind == "stem") "stemmed, for search" else "exact, for search.exact",
      ")"
    )
    tbl <- paste0("oaapi_docs_", kind)
    DBI::dbExecute(
      con,
      paste0(
        "CREATE TABLE ",
        tbl,
        " AS SELECT oaapi_id, oaapi_title AS title, ",
        "oaapi_abstract AS abstract, oaapi_fulltext AS fulltext, ",
        "oaapi_keywords AS keywords FROM works"
      )
    )
    DBI::dbExecute(
      con,
      paste0(
        "PRAGMA create_fts_index('",
        tbl,
        "', 'oaapi_id', 'title', 'abstract', 'fulltext', 'keywords', ",
        if (kind == "stem") {
          "stemmer = 'porter', stopwords = 'english'"
        } else {
          "stemmer = 'none', stopwords = 'none'"
        },
        ")"
      )
    )
  }
  invisible(con)
}

#' The files that hold works: an `id` and a `title` or `display_name` column
#'
#' A project folder can hold other tables too (openalexSnowball edges, the
#' `members/` of a collection); they are skipped with a message.
#' @keywords internal
#' @noRd
.api_works_files <- function(con, files) {
  schemas <- lapply(files, function(f) {
    DBI::dbGetQuery(
      con,
      paste0(
        "DESCRIBE SELECT * FROM read_parquet(",
        DBI::dbQuoteLiteral(con, f),
        ")"
      )
    )[, c("column_name", "column_type")]
  })
  is_works <- vapply(
    schemas,
    function(d) {
      "id" %in%
        d$column_name &&
        any(c("title", "display_name") %in% d$column_name)
    },
    TRUE
  )
  if (!any(is_works)) {
    stop(
      "None of the Parquet files holds works (columns `id` and `title` or ",
      "`display_name`).",
      call. = FALSE
    )
  }
  if (!all(is_works)) {
    message(
      "Skipping ",
      sum(!is_works),
      " Parquet file(s) that hold no works, e.g. ",
      files[!is_works][[1]]
    )
  }
  list(
    files = files[is_works],
    types = unique(do.call(rbind, schemas[is_works]))
  )
}

#' Columns the filters compare as numbers, dates or booleans, and the types
#' they accept (a regex on the DuckDB type)
#' @keywords internal
#' @noRd
.api_column_types <- list(
  publication_year = c(
    "INTEGER",
    "^(TINYINT|SMALLINT|INTEGER|BIGINT|HUGEINT|U(TINY|SMALL|BIG)?INT(EGER)?)$"
  ),
  cited_by_count = c(
    "BIGINT",
    "^(TINYINT|SMALLINT|INTEGER|BIGINT|HUGEINT|U(TINY|SMALL|BIG)?INT(EGER)?)$"
  ),
  fwci = c(
    "DOUBLE",
    "^(TINYINT|SMALLINT|INTEGER|BIGINT|HUGEINT|FLOAT|DOUBLE|DECIMAL.*)$"
  ),
  publication_date = c("DATE", "^(DATE|TIMESTAMP.*)$"),
  is_retracted = c("BOOLEAN", "^BOOLEAN$"),
  is_paratext = c("BOOLEAN", "^BOOLEAN$"),
  # the snapshot stores it as a JSON string; served and searched as a MAP
  abstract_inverted_index = c("MAP(VARCHAR, BIGINT[])", "^MAP\\(")
)

#' Tell which columns have different types in different files
#'
#' DuckDB then reads them as one common type, often text (a number in one
#' download, a string in another). The filter columns are cast back
#' (`.api_restore_types()`); other columns are served in the common type.
#' @keywords internal
#' @noRd
.api_report_merged_types <- function(types) {
  # compare the kind of type only (VARCHAR, BIGINT, STRUCT, STRUCT[], ...):
  # structs differing in field order or in nested fields are merged by name,
  # which is harmless
  kind <- types$column_type
  repeat {
    k <- gsub("\\([^()]*\\)", "", kind)
    if (identical(k, kind)) {
      break
    }
    kind <- k
  }
  kinds <- unique(data.frame(column_name = types$column_name, kind = kind))
  n <- table(kinds$column_name)
  mixed <- names(n)[n > 1]
  for (col in mixed) {
    message(
      "Column `",
      col,
      "` has different types in different files (",
      paste(
        unique(types$column_type[types$column_name == col]),
        collapse = ", "
      ),
      "); they are read as one common type."
    )
  }
  invisible(mixed)
}

#' `REPLACE (...)` casting filter columns back to their type, or ""
#'
#' A column read as another type (e.g. `cited_by_count` as text, because one
#' file had it as text) is cast with TRY_CAST; values that cannot be read
#' become NULL, with a message saying how many.
#' @keywords internal
#' @noRd
.api_restore_types <- function(con, src, desc) {
  out <- character(0)
  for (col in intersect(names(.api_column_types), desc$column_name)) {
    want <- .api_column_types[[col]]
    type <- desc$column_type[desc$column_name == col]
    if (grepl(want[[2]], type)) {
      next
    }
    q <- DBI::dbQuoteIdentifier(con, col)
    # a MAP is read from text as JSON (DuckDB's own text form of a MAP differs)
    if (startsWith(want[[1]], "MAP")) {
      q <- paste0("TRY_CAST(", q, " AS JSON)")
    }
    bad <- if (startsWith(want[[1]], "MAP")) {
      paste0("NOT json_valid(", DBI::dbQuoteIdentifier(con, col), ")")
    } else {
      paste0("TRY_CAST(", q, " AS ", want[[1]], ") IS NULL")
    }
    lost <- DBI::dbGetQuery(
      con,
      paste0(
        "SELECT count(*) AS n FROM ",
        src,
        " WHERE ",
        q,
        " IS NOT NULL AND ",
        bad
      )
    )$n
    message(
      "Column `",
      col,
      "` is read as ",
      type,
      "; converted back to ",
      want[[1]],
      if (lost > 0) {
        paste0(" (", lost, " value(s) could not be read and are missing)")
      },
      "."
    )
    out <- c(
      out,
      paste0(
        "TRY_CAST(",
        q,
        " AS ",
        want[[1]],
        ") AS ",
        DBI::dbQuoteIdentifier(con, col)
      )
    )
  }
  if (length(out)) paste0("REPLACE (", paste(out, collapse = ", "), ")") else ""
}

#' The abstract text from `abstract_inverted_index` (SQL expression)
#'
#' The words sorted by position, joined by single spaces; NULL for a NULL or
#' empty index. `json_each()` keeps a repeated key (a MAP cast fails on it in
#' DuckDB >= 2.0). Same as
#' `openalexPro::oa_works_abstract_sql()`, copied so that openalexAPI does not
#' import openalexPro for one expression (a test checks that both agree).
#' @keywords internal
#' @noRd
.api_abstract_sql <- paste0(
  "(SELECT string_agg(word, ' ' ORDER BY pos) ",
  "FROM (SELECT e.key AS word, unnest(e.value::BIGINT[]) AS pos ",
  "FROM json_each(abstract_inverted_index::JSON) e))"
)

#' A JSON-string inverted index as a MAP (NULL if it cannot be cast)
#' @keywords internal
#' @noRd
.api_aii_cast <- "TRY_CAST(TRY_CAST(abstract_inverted_index AS JSON) AS MAP(VARCHAR, BIGINT[]))"

#' Inverted indexes with duplicate keys
#'
#' Some snapshot records repeat a word as a key (`{"social": [3], ...,
#' "social": [9]}`). Such JSON cannot be cast to a MAP (the cast leaves NULL),
#' so the positions of each word are merged here, and the abstract text is
#' built from the merged index.
#'
#' @keywords internal
#' @noRd
.api_merge_duplicate_keys <- function(con, src) {
  DBI::dbExecute(
    con,
    paste0(
      "CREATE TEMP TABLE oaapi_dup AS ",
      "SELECT i, map_from_entries(list({key: k, value: p})) AS m FROM (",
      "  SELECT id_key(s.id) AS i, e.key AS k, ",
      "    list_sort(list_distinct(flatten(list(CAST(e.value AS BIGINT[]))))) AS p ",
      "  FROM (SELECT id, abstract_inverted_index AS j FROM ",
      src,
      "        WHERE id IS NOT NULL AND json_valid(abstract_inverted_index) AND ",
      .api_aii_cast,
      " IS NULL) s, json_each(s.j) e ",
      "  GROUP BY ALL) GROUP BY i"
    )
  )
  on.exit(DBI::dbExecute(con, "DROP TABLE IF EXISTS oaapi_dup"), add = TRUE)
  DBI::dbExecute(
    con,
    paste0(
      "UPDATE works SET abstract_inverted_index = oaapi_dup.m FROM oaapi_dup ",
      "WHERE works.oaapi_id = oaapi_dup.i AND works.abstract_inverted_index IS NULL"
    )
  )
  DBI::dbExecute(
    con,
    paste0(
      "UPDATE works SET oaapi_abstract = ",
      .api_abstract_sql,
      " WHERE oaapi_id IN (SELECT i FROM oaapi_dup)"
    )
  )
  invisible(con)
}

#' Rebuild `abstract_inverted_index` from the abstract text (JSONL-path corpora)
#'
#' The JSONL path of openalexPro deletes it, but OpenAlex responses carry it,
#' and openalexPro rebuilds `abstract` from it when it converts a response.
#' Words are split on single spaces, as openalexPro joins them.
#' @keywords internal
#' @noRd
.api_add_inverted_index <- function(con) {
  DBI::dbExecute(
    con,
    "
    CREATE TEMP TABLE oaapi_aii AS
    SELECT oaapi_id,
           map_from_entries(list({'k': w, 'v': pos} ORDER BY w)) AS aii
    FROM (
      SELECT oaapi_id, w, list(i - 1 ORDER BY i) AS pos
      FROM (
        SELECT oaapi_id, unnest(ws) AS w, unnest(range(1, len(ws) + 1)) AS i
        FROM (SELECT oaapi_id, string_split(oaapi_abstract, ' ') AS ws
              FROM works WHERE oaapi_abstract IS NOT NULL AND oaapi_abstract <> '')
      )
      GROUP BY oaapi_id, w
    )
    GROUP BY oaapi_id"
  )
  DBI::dbExecute(
    con,
    "ALTER TABLE works ADD COLUMN abstract_inverted_index MAP(VARCHAR, BIGINT[])"
  )
  DBI::dbExecute(
    con,
    "
    UPDATE works SET abstract_inverted_index = oaapi_aii.aii
    FROM oaapi_aii WHERE works.oaapi_id = oaapi_aii.oaapi_id"
  )
  invisible(con)
}

#' Columns of `works` that are served in responses
#' @keywords internal
#' @noRd
.api_served_columns <- function(con) {
  cols <- DBI::dbGetQuery(con, "DESCRIBE works")$column_name
  cols[!startsWith(cols, "oaapi_") & !cols %in% .api_not_served]
}

#' Open a prepared corpus database read-only
#' @keywords internal
#' @noRd
.api_open <- function(db) {
  .api_con(db, read_only = TRUE)
}

#' md5 of a character vector
#' @keywords internal
#' @noRd
.api_md5 <- function(x) {
  f <- tempfile()
  on.exit(unlink(f))
  writeLines(x, f, useBytes = TRUE)
  unname(tools::md5sum(f))
}
