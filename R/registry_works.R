# Column registry for works: OQO `column_id` -> SQL.
#
# The keys are the column ids OpenAlex's /query endpoint emits, as surveyed in
# tools/spike_findings.md (not the column reference doc). Each entry is a
# list with
#   need: top-level corpus columns it needs (else "not available"; whether a
#     struct has the field too is checked by `.api_available()`)
#   cond: function(op, value, con) -> SQL condition
#   sort: SQL expression to sort by (scalars only), or NULL
#   missing: SQL condition for a `null` value (field missing), or NULL
#
# Adding a column: one entry here and one test.

#' Error with an HTTP status, turned into an OpenAlex-shaped response
#' @keywords internal
#' @noRd
.api_abort <- function(message, status = 400L, body = NULL) {
  # `body`: a JSON response to pass through unchanged (OpenAlex's own error)
  stop(structure(
    class = c("oaapi_error", "error", "condition"),
    list(message = message, status = status, body = body, call = NULL)
  ))
}

# -- value checks ---------------------------------------------------------------

.api_num <- function(v, column) {
  n <- if (is.numeric(v) || is.character(v)) {
    suppressWarnings(as.numeric(v))
  } else {
    NA
  }
  if (length(n) != 1L || !is.finite(n)) {
    .api_abort(sprintf("`%s` needs a number, not `%s`.", column, format(v)))
  }
  format(n, scientific = FALSE)
}

.api_bool <- function(v, column) {
  b <- if (is.logical(v)) {
    v
  } else if (is.character(v)) {
    tolower(v) %in% c("true")
  } else {
    NA
  }
  if (is.character(v) && !tolower(v) %in% c("true", "false")) {
    b <- NA
  }
  if (length(b) != 1L || is.na(b)) {
    .api_abort(sprintf(
      "`%s` needs true or false, not `%s`.",
      column,
      format(v)
    ))
  }
  b
}

.api_date <- function(v, column) {
  if (!is.character(v) || is.na(as.Date(v, optional = TRUE))) {
    .api_abort(sprintf(
      "`%s` needs a date (YYYY-MM-DD), not `%s`.",
      column,
      format(v)
    ))
  }
  paste0("DATE '", format(as.Date(v)), "'")
}

.api_ops <- c(is = "=", ">" = ">", ">=" = ">=", "<" = "<", "<=" = "<=")

.api_op <- function(op, column, allowed = names(.api_ops)) {
  if (!op %in% allowed) {
    .api_abort(sprintf("Operator `%s` is not supported for `%s`.", op, column))
  }
  .api_ops[[op]]
}

# -- entry constructors -----------------------------------------------------------

# A list that is missing or empty
.reg_empty <- function(expr) paste0("coalesce(len(", expr, "), 0) = 0")

# A number column (`>`, `>=`, `<`, `<=`, `is`)
.reg_num <- function(expr, need) {
  force(expr) # built in loops: no lazy promise
  list(
    need = need,
    kind = "number",
    sort = expr,
    missing = paste(expr, "IS NULL"),
    cond = function(op, v, con, column) {
      paste(expr, .api_op(op, column), .api_num(v, column))
    }
  )
}

# A date column; `fixed_op` for from_/to_publication_date
.reg_date <- function(expr, need, fixed_op = NULL) {
  force(expr) # built in loops: no lazy promise
  list(
    need = need,
    kind = "date",
    sort = expr,
    missing = if (is.null(fixed_op)) paste(expr, "IS NULL"),
    cond = function(op, v, con, column) {
      if (!is.null(fixed_op)) {
        .api_op(op, column, "is")
        op <- fixed_op
      }
      paste(expr, .api_op(op, column), .api_date(v, column))
    }
  )
}

# A string column, compared ignoring case
.reg_str <- function(expr, need) {
  force(expr) # built in loops: no lazy promise
  list(
    need = need,
    kind = "text",
    sort = expr,
    missing = paste(expr, "IS NULL"),
    cond = function(op, v, con, column) {
      .api_op(op, column, "is")
      paste0(
        "lower(",
        expr,
        ") = lower(",
        DBI::dbQuoteLiteral(con, as.character(v)),
        ")"
      )
    }
  )
}

# A list of strings, any element matching (ignoring case)
.reg_str_list <- function(expr, need) {
  force(expr) # built in loops: no lazy promise
  list(
    need = need,
    kind = "text",
    sort = NULL,
    missing = .reg_empty(expr),
    cond = function(op, v, con, column) {
      .api_op(op, column, "is")
      paste0(
        "list_contains(list_transform(",
        expr,
        ", lambda x: lower(x)), lower(",
        DBI::dbQuoteLiteral(con, as.character(v)),
        "))"
      )
    }
  )
}

# An ID column, compared on id_key()
.reg_id <- function(expr, need) {
  force(expr) # built in loops: no lazy promise
  list(
    need = need,
    kind = "id",
    sort = NULL,
    missing = paste(expr, "IS NULL"),
    cond = function(op, v, con, column) {
      .api_op(op, column, "is")
      paste0(
        "id_key(",
        expr,
        ") = ",
        DBI::dbQuoteLiteral(con, openalexEcosystemCore::eco_id_key(v))
      )
    }
  )
}

# A list of IDs, any element matching on id_key()
.reg_id_list <- function(expr, need) {
  force(expr) # built in loops: no lazy promise
  list(
    need = need,
    kind = "id",
    sort = NULL,
    missing = .reg_empty(expr),
    cond = function(op, v, con, column) {
      .api_op(op, column, "is")
      paste0(
        "list_contains(list_transform(",
        expr,
        ", lambda x: id_key(x)), ",
        DBI::dbQuoteLiteral(con, openalexEcosystemCore::eco_id_key(v)),
        ")"
      )
    }
  )
}

# A boolean column, or a condition (`has_doi`): true -> it, false -> its negation
.reg_bool <- function(expr, need) {
  force(expr) # built in loops: no lazy promise
  list(
    need = need,
    kind = "boolean",
    sort = NULL,
    cond = function(
      op,
      v,
      con,
      column
    ) {
      .api_op(op, column, "is")
      if (.api_bool(v, column)) {
        paste0("(", expr, ")")
      } else {
        paste0("NOT (", expr, ")")
      }
    }
  )
}

# -- the registry -----------------------------------------------------------------

#' The works column registry
#' @keywords internal
#' @noRd
.api_registry_works <- function(con = NULL) {
  inst_list <- function(field) {
    paste0(
      "flatten(list_transform(authorships, lambda a: ",
      "list_transform(a.institutions, lambda i: i.",
      field,
      ")))"
    )
  }
  list(
    "type" = .reg_str("type", "type"),
    "publication_year" = .reg_num("publication_year", "publication_year"),
    "from_publication_date" = .reg_date(
      "publication_date",
      "publication_date",
      ">="
    ),
    "to_publication_date" = .reg_date(
      "publication_date",
      "publication_date",
      "<="
    ),
    "publication_date" = .reg_date("publication_date", "publication_date"),
    "from_created_date" = .reg_date(
      "TRY_CAST(created_date AS DATE)",
      "created_date",
      ">="
    ),
    "to_created_date" = .reg_date(
      "TRY_CAST(created_date AS DATE)",
      "created_date",
      "<="
    ),
    "language" = .reg_str("language", "language"),
    "open_access.is_oa" = .reg_bool(
      "coalesce(open_access.is_oa, false)",
      "open_access"
    ),
    "open_access.oa_status" = .reg_str("open_access.oa_status", "open_access"),
    # the corpus has a full text (`<prefix>_fulltext`) of the work
    "has_fulltext" = .reg_bool("oaapi_fulltext IS NOT NULL", "id"),
    "open_access.any_repository_has_fulltext" = .reg_bool(
      "coalesce(open_access.any_repository_has_fulltext, false)",
      "open_access"
    ),
    "best_oa_location.license" = .reg_str(
      "best_oa_location.license",
      "best_oa_location"
    ),
    "is_retracted" = .reg_bool("coalesce(is_retracted, false)", "is_retracted"),
    "is_paratext" = .reg_bool("coalesce(is_paratext, false)", "is_paratext"),
    "has_doi" = .reg_bool("oaapi_doi IS NOT NULL", "doi"),
    "has_abstract" = .reg_bool("coalesce(oaapi_abstract, '') <> ''", "id"),
    "has_references" = .reg_bool(
      "coalesce(len(referenced_works), 0) > 0",
      "referenced_works"
    ),
    "cited_by_count" = .reg_num("cited_by_count", "cited_by_count"),
    "fwci" = .reg_num("fwci", "fwci"),
    "citation_normalized_percentile.value" = .reg_num(
      "citation_normalized_percentile.value",
      "citation_normalized_percentile"
    ),
    "citation_normalized_percentile.is_in_top_1_percent" = .reg_bool(
      "coalesce(citation_normalized_percentile.is_in_top_1_percent, false)",
      "citation_normalized_percentile"
    ),
    "citation_normalized_percentile.is_in_top_10_percent" = .reg_bool(
      "coalesce(citation_normalized_percentile.is_in_top_10_percent, false)",
      "citation_normalized_percentile"
    ),
    "authors_count" = .reg_num("coalesce(len(authorships), 0)", "authorships"),
    "authorships.author.id" = .reg_id_list(
      "list_transform(authorships, lambda a: a.author.id)",
      "authorships"
    ),
    "authorships.institutions.id" = .reg_id_list(
      inst_list("id"),
      "authorships"
    ),
    "authorships.institutions.country_code" = .reg_str_list(
      inst_list("country_code"),
      "authorships"
    ),
    "authorships.institutions.type" = .reg_str_list(
      inst_list("type"),
      "authorships"
    ),
    "authorships.countries" = .reg_str_list(
      "flatten(list_transform(authorships, lambda a: a.countries))",
      "authorships"
    ),
    # an institution or any institution above it (OpenAlex's `institutions` lineage)
    "authorships.institutions.lineage" = .reg_id_list(
      paste0(
        "flatten(list_transform(authorships, lambda a: ",
        "flatten(list_transform(a.institutions, lambda i: i.lineage))))"
      ),
      "authorships"
    ),
    "authorships.author.orcid" = .reg_id_list(
      "list_transform(authorships, lambda a: a.author.orcid)",
      "authorships"
    ),
    "funders.id" = .reg_id_list(
      "list_transform(funders, lambda f: f.id)",
      "funders"
    ),
    "primary_location.source.id" = .reg_id(
      "primary_location.source.id",
      "primary_location"
    ),
    "primary_location.source.type" = .reg_str(
      "primary_location.source.type",
      "primary_location"
    ),
    "primary_location.source.issn" = .reg_str_list(
      "primary_location.source.issn",
      "primary_location"
    ),
    # publisher lineage: OpenAlex's translator emits the host_organization name,
    # its v2 OQL examples the publisher_lineage one
    "primary_location.source.host_organization_lineage" = .reg_id_list(
      "primary_location.source.host_organization_lineage",
      "primary_location"
    ),
    "primary_location.source.publisher_lineage" = .reg_id_list(
      "primary_location.source.host_organization_lineage",
      "primary_location"
    ),
    "primary_topic.id" = .reg_id("primary_topic.id", "primary_topic"),
    "primary_topic.subfield.id" = .reg_id(
      "primary_topic.subfield.id",
      "primary_topic"
    ),
    "primary_topic.field.id" = .reg_id(
      "primary_topic.field.id",
      "primary_topic"
    ),
    "primary_topic.domain.id" = .reg_id(
      "primary_topic.domain.id",
      "primary_topic"
    ),
    "topics.id" = .reg_id_list(
      "list_transform(topics, lambda t: t.id)",
      "topics"
    ),
    "keywords.id" = .reg_id_list(
      "list_transform(keywords, lambda k: k.id)",
      "keywords"
    ),
    "sustainable_development_goals.id" = .reg_id_list(
      "list_transform(sustainable_development_goals, lambda s: s.id)",
      "sustainable_development_goals"
    ),
    "ids.openalex" = .reg_id("id", "id"),
    "ids.pmid" = .reg_id("ids.pmid", "ids"),
    "ids.pmcid" = .reg_id("ids.pmcid", "ids"),
    "doi" = list(
      kind = "id",
      need = "doi",
      sort = NULL,
      missing = "oaapi_doi IS NULL",
      cond = function(op, v, con, column) {
        .api_op(op, column, "is")
        paste0(
          "oaapi_doi = ",
          DBI::dbQuoteLiteral(con, openalexEcosystemCore::eco_normalize_doi(v))
        )
      }
    ),
    # `cites:` -- works of the corpus whose references contain the ID
    "referenced_works" = list(
      kind = "id",
      need = "referenced_works",
      sort = NULL,
      missing = .reg_empty("oaapi_refs"),
      cond = function(op, v, con, column) {
        .api_op(op, column, "is")
        paste0(
          "list_contains(oaapi_refs, ",
          DBI::dbQuoteLiteral(con, openalexEcosystemCore::eco_id_key(v)),
          ")"
        )
      }
    ),
    # works the given work cites, as far as they are in the corpus
    "cited_by" = list(
      kind = "id",
      need = "referenced_works",
      sort = NULL,
      cond = function(op, v, con, column) {
        .api_op(op, column, "is")
        paste0(
          "oaapi_id IN (SELECT unnest(oaapi_refs) FROM works WHERE oaapi_id = ",
          DBI::dbQuoteLiteral(con, openalexEcosystemCore::eco_id_key(v)),
          ")"
        )
      }
    )
  ) |>
    c(.api_search_entries(), .api_extra_columns(con)$registry)
}

# -- group_by keys ----------------------------------------------------------------

#' Group keys for works: `column_id` -> SQL giving each work a list of
#' `{g, k, d}` structs: the group identity, the key as returned, the display
#' name. For IDs `g` is `id_key()`, so an ID stored in several forms is one
#' group (shown with one of its stored forms).
#'
#' Key formats follow OpenAlex's group_by responses (surveyed live): entity IDs
#' as stored (`https://openalex.org/T10341`), slugs of non-native entities
#' under `https://openalex.org/<entity>/` (`types/article`, `countries/AU`),
#' plain values for years, counts, booleans, `oa_status` and institution
#' types. Display names are the entity's `display_name`; for countries,
#' languages and licenses OpenAlex shows a full name ("Australia"), the corpus
#' only has the code, which is shown instead. Columns OpenAlex cannot group by
#' (dates, `fwci`, `doi`, `cited_by`) are absent.
#' @keywords internal
#' @noRd
.api_groups_works <- function(con = NULL) {
  pair <- function(k, d, g) {
    sprintf(
      "{'g': CAST(%s AS VARCHAR), 'k': CAST(%s AS VARCHAR), 'd': CAST(%s AS VARCHAR)}",
      g,
      k,
      d
    )
  }
  one <- function(k, d = k, id = FALSE) {
    paste0("[", pair(k, d, if (id) paste0("id_key(", k, ")") else k), "]")
  }
  many <- function(lst, k, d = k, id = FALSE) {
    sprintf(
      "list_transform(%s, lambda x: %s)",
      lst,
      pair(k, d, if (id) paste0("id_key(", k, ")") else k)
    )
  }
  # slug keys are URL-encoded as OpenAlex does (`source-types/ebook%20platform`)
  pre <- function(entity, x) {
    sprintf("'https://openalex.org/%s/' || replace(%s, ' ', '%%20')", entity, x)
  }
  inst <- "flatten(list_transform(authorships, lambda a: a.institutions))"
  countries <- "flatten(list_transform(authorships, lambda a: a.countries))"
  c(
    "type" = one(pre("types", "type"), "type"),
    "publication_year" = one("publication_year"),
    "language" = one(pre("languages", "language"), "language"),
    "open_access.is_oa" = one("open_access.is_oa"),
    "open_access.oa_status" = one("open_access.oa_status"),
    "has_fulltext" = one("oaapi_fulltext IS NOT NULL"),
    "open_access.any_repository_has_fulltext" = one(
      "open_access.any_repository_has_fulltext"
    ),
    "citation_normalized_percentile.is_in_top_1_percent" = one(
      "citation_normalized_percentile.is_in_top_1_percent"
    ),
    "citation_normalized_percentile.is_in_top_10_percent" = one(
      "citation_normalized_percentile.is_in_top_10_percent"
    ),
    "best_oa_location.license" = one(
      pre("licenses", "best_oa_location.license"),
      "best_oa_location.license"
    ),
    "is_retracted" = one("is_retracted"),
    "is_paratext" = one("is_paratext"),
    "has_doi" = one("oaapi_doi IS NOT NULL"),
    "has_abstract" = one("coalesce(oaapi_abstract, '') <> ''"),
    "has_references" = one("coalesce(len(referenced_works), 0) > 0"),
    "cited_by_count" = one("cited_by_count"),
    "authors_count" = one("coalesce(len(authorships), 0)"),
    "authorships.author.id" = many(
      "authorships",
      "x.author.id",
      "x.author.display_name",
      id = TRUE
    ),
    "authorships.institutions.id" = many(
      inst,
      "x.id",
      "x.display_name",
      id = TRUE
    ),
    "authorships.institutions.country_code" = many(
      inst,
      pre("countries", "upper(x.country_code)"),
      "upper(x.country_code)"
    ),
    "authorships.institutions.type" = many(inst, "x.type"),
    "authorships.countries" = many(
      countries,
      pre("countries", "upper(x)"),
      "upper(x)"
    ),
    # lineage: the name is known where the ID is the work's own institution
    "authorships.institutions.lineage" = paste0(
      "flatten(list_transform(authorships, lambda a: flatten(list_transform(a.institutions, ",
      "lambda i: list_transform(i.lineage, lambda x: ",
      pair("x", "CASE WHEN x = i.id THEN i.display_name END", "id_key(x)"),
      ")))))"
    ),
    "authorships.author.orcid" = many(
      "authorships",
      "x.author.orcid",
      id = TRUE
    ),
    "funders.id" = many("funders", "x.id", "x.display_name", id = TRUE),
    "primary_location.source.id" = one(
      "primary_location.source.id",
      "primary_location.source.display_name",
      id = TRUE
    ),
    "primary_location.source.type" = one(
      pre("source-types", "primary_location.source.type"),
      "primary_location.source.type"
    ),
    "primary_location.source.issn" = many("primary_location.source.issn", "x"),
    # publishers with their names (oaapi_publishers, built by prepare_corpus())
    "primary_location.source.host_organization_lineage" = many(
      "oaapi_publishers",
      "x.id",
      "coalesce(x.name, x.id)",
      id = TRUE
    ),
    "primary_location.source.publisher_lineage" = many(
      "oaapi_publishers",
      "x.id",
      "coalesce(x.name, x.id)",
      id = TRUE
    ),
    "primary_topic.subfield.id" = one(
      "primary_topic.subfield.id",
      "primary_topic.subfield.display_name",
      id = TRUE
    ),
    "primary_topic.id" = one(
      "primary_topic.id",
      "primary_topic.display_name",
      id = TRUE
    ),
    "primary_topic.field.id" = one(
      "primary_topic.field.id",
      "primary_topic.field.display_name",
      id = TRUE
    ),
    "primary_topic.domain.id" = one(
      "primary_topic.domain.id",
      "primary_topic.domain.display_name",
      id = TRUE
    ),
    "topics.id" = many("topics", "x.id", "x.display_name", id = TRUE),
    "keywords.id" = many("keywords", "x.id", "x.display_name", id = TRUE),
    "sustainable_development_goals.id" = many(
      "sustainable_development_goals",
      pre("sdgs", "id_key(x.id)"),
      "x.display_name"
    ),
    "ids.openalex" = one("id", id = TRUE),
    "referenced_works" = many("referenced_works", "x", id = TRUE),
    .api_extra_columns(con)$groups
  )
}

#' Filters, searches, sorts and groups for the corpus's extra columns
#'
#' Extra columns are named `<prefix>_<name>` with a registered prefix
#' (STANDARD.md S5/I5, `openalexEcosystemCore::standard_prefixes()`), e.g.
#' `policy_doc_type` or `overton_citation_count`. They are used under their
#' own names, by type: text (`is`, ignoring case; `<column>.search` and
#' `.search.exact` as words and phrases, like author names), lists of text
#' (any element), numbers (`is`, `>`, `<`, ranges; sort), true/false, and
#' dates (comparisons; sort). Text, lists, numbers and true/false can be
#' grouped by. Other types (structs, maps) are only served.
#'
#' `con`: a connection with the `works` table, or `NULL` (no extra columns).
#' @return A list: `registry` (entries as in `.api_registry_works()`) and
#'   `groups` (SQL as in `.api_groups_works()`).
#' @keywords internal
#' @noRd
.api_extra_columns <- function(con) {
  none <- list(registry = list(), groups = character(0))
  if (is.null(con)) {
    return(none)
  }
  desc <- tryCatch(
    DBI::dbGetQuery(con, "DESCRIBE works"),
    error = function(e) NULL
  )
  if (is.null(desc)) {
    return(none)
  }
  prefixes <- openalexEcosystemCore::standard_prefixes()$prefix
  re <- paste0("^(", paste(prefixes, collapse = "|"), ")_[A-Za-z0-9_]+$")
  desc <- desc[grepl(re, desc$column_name), , drop = FALSE]
  pair <- function(x) {
    sprintf(
      "{'g': CAST(%1$s AS VARCHAR), 'k': CAST(%1$s AS VARCHAR), 'd': CAST(%1$s AS VARCHAR)}",
      x
    )
  }
  registry <- list()
  groups <- character(0)
  for (i in seq_len(nrow(desc))) {
    name <- desc$column_name[[i]]
    type <- desc$column_type[[i]]
    e <- as.character(DBI::dbQuoteIdentifier(con, name))
    one <- paste0("[", pair(e), "]")
    many <- paste0("list_transform(", e, ", lambda x: ", pair("x"), ")")
    search <- function(list_expr) {
      for (exact in c(FALSE, TRUE)) {
        s <- .api_list_search_entry(list_expr, exact)
        s$need <- name
        registry[[paste0(name, ".search", if (exact) ".exact")]] <<- s
      }
    }
    if (type == "VARCHAR") {
      registry[[name]] <- .reg_str(e, name)
      search(paste0("[", e, "]"))
      groups[[name]] <- one
    } else if (type == "VARCHAR[]") {
      registry[[name]] <- .reg_str_list(e, name)
      search(e)
      groups[[name]] <- many
    } else if (
      grepl(
        "^(U?(TINY|SMALL|BIG|HUGE)?INT(EGER)?|FLOAT|DOUBLE|REAL|DECIMAL.*)$",
        type
      )
    ) {
      registry[[name]] <- .reg_num(e, name)
      groups[[name]] <- one
    } else if (type == "BOOLEAN") {
      registry[[name]] <- .reg_bool(e, name)
      registry[[name]]$missing <- paste(e, "IS NULL")
      groups[[name]] <- one
    } else if (grepl("^(DATE|TIMESTAMP)", type)) {
      registry[[name]] <- .reg_date(e, name)
    }
  }
  list(registry = registry, groups = groups)
}

#' Registry columns the corpus can answer
#'
#' `need` names top-level columns only; a struct can still lack the field
#' (Zenodo works have `authorships`, but no `institutions.lineage`). So each
#' column's SQL is bound once, without reading rows (`LIMIT 0`), and a column
#' DuckDB cannot bind is not available.
#' @return Names of `.api_registry_works(con)`.
#' @keywords internal
#' @noRd
.api_available <- function(con, columns) {
  reg <- .api_registry_works(con)
  groups <- .api_groups_works(con)
  ok <- function(name) {
    e <- reg[[name]]
    if (!all(e$need %in% columns)) {
      return(FALSE)
    }
    sql <- c(
      e$sort,
      e$missing,
      if (name %in% names(groups)) groups[[name]],
      if (isTRUE(e$search)) unlist(e$parts("has", "x", con, name)$regex)
    )
    if (!length(sql)) {
      return(TRUE)
    }
    tryCatch(
      {
        DBI::dbGetQuery(
          con,
          paste("SELECT", paste(sql, collapse = ", "), "FROM works LIMIT 0")
        )
        TRUE
      },
      error = function(err) {
        if (!grepl("Binder Error", conditionMessage(err), fixed = TRUE)) {
          stop(err)
        }
        FALSE
      }
    )
  }
  names(reg)[vapply(names(reg), ok, TRUE)]
}
