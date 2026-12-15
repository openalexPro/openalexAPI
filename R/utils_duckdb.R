# DuckDB connection helpers, on openalexEcosystemCore's eco_con().

#' Open a DuckDB connection with the json and fts extensions and the id macros
#'
#' Extensions are installed and loaded explicitly: CI runners do not
#' auto-download them.
#'
#' @param dbdir Database file, or `":memory:"`.
#' @param read_only Open read-only.
#' @return A DBI connection. The caller disconnects.
#' @keywords internal
#' @noRd
.api_con <- function(dbdir = ":memory:", read_only = FALSE) {
  # preserve_order = TRUE keeps DuckDB's default; .api_build() switches it off
  con <- openalexEcosystemCore::eco_con(
    preserve_order = TRUE,
    extensions = c("json", "fts"),
    dbdir = dbdir,
    read_only = read_only
  )
  .api_macros(con)
  con
}

#' Create the id / DOI normalisation macros
#'
#' IDs come in several forms: a full URL (`https://openalex.org/W123`), bare
#' (`W123`), `openalex:W123`, or with any other letter prefix (`ABC123`,
#' `wZ...`). `id_key()` strips a leading `openalex:` and everything up to the
#' last `/` and upper-cases the rest, making no assumption about the prefix:
#' the same as `openalexEcosystemCore::eco_id_key()`. `doi_key()` strips a
#' `doi.org` URL or `doi:` prefix and lower-cases. Both are `TEMP` macros, so they also work on a
#' read-only connection.
#'
#' @keywords internal
#' @noRd
.api_macros <- function(con) {
  DBI::dbExecute(
    con,
    paste(
      "CREATE OR REPLACE TEMP MACRO id_key(x) AS",
      "upper(regexp_replace(regexp_replace(CAST(x AS VARCHAR), '^openalex:', '', 'i'), '^.*/', ''))"
    )
  )
  DBI::dbExecute(
    con,
    paste(
      "CREATE OR REPLACE TEMP MACRO doi_key(x) AS",
      "lower(regexp_replace(CAST(x AS VARCHAR),",
      "'^(https?://(dx\\.)?doi\\.org/|doi:)', '', 'i'))"
    )
  )
  # a link end (K4): a DOI, an OpenAlex or bare ID, or anything else as is
  DBI::dbExecute(
    con,
    paste(
      "CREATE OR REPLACE TEMP MACRO link_key(x) AS CASE",
      "WHEN regexp_matches(CAST(x AS VARCHAR), '^(https?://(dx\\.)?doi\\.org/|doi:|10\\.)', 'i')",
      "THEN 'doi:' || doi_key(x)",
      "WHEN regexp_matches(CAST(x AS VARCHAR), '^(https?://openalex\\.org/|openalex:)', 'i')",
      "  OR NOT regexp_matches(CAST(x AS VARCHAR), '[:/]') THEN id_key(x)",
      "ELSE CAST(x AS VARCHAR) END"
    )
  )
  invisible(con)
}

#' Same as `link_key()`, in R, for values arriving in requests
#' @keywords internal
#' @noRd
.api_link_key <- function(x) {
  x <- as.character(x)
  ifelse(
    grepl("^(https?://(dx\\.)?doi\\.org/|doi:|10\\.)", x, ignore.case = TRUE),
    paste0("doi:", openalexEcosystemCore::eco_normalize_doi(x)),
    ifelse(
      grepl("^(https?://openalex\\.org/|openalex:)", x, ignore.case = TRUE) |
        !grepl("[:/]", x),
      openalexEcosystemCore::eco_id_key(x),
      x
    )
  )
}
