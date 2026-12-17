
<!-- README.md is generated from README.Rmd. Please edit that file -->

# openalexAPI

<!-- badges: start -->

[![r-universe](https://openalexpro.r-universe.dev/badges/openalexAPI)](https://openalexpro.r-universe.dev/openalexAPI)
[![Status:
beta](https://img.shields.io/badge/status-beta-orange.svg)](https://github.com/openalexPro/openalexAPI)
[![main](https://img.shields.io/github/r-package/v/openalexPro/openalexAPI/main?label=main)](https://github.com/openalexPro/openalexAPI/tree/main)
[![CI
main](https://img.shields.io/github/actions/workflow/status/openalexPro/openalexAPI/R-CMD-check.yaml?branch=main&label=CI%20main)](https://github.com/openalexPro/openalexAPI/actions/workflows/R-CMD-check.yaml?query=branch%3Amain)
[![dev](https://img.shields.io/github/r-package/v/openalexPro/openalexAPI/dev?label=dev)](https://github.com/openalexPro/openalexAPI/tree/dev)
[![CI
dev](https://img.shields.io/github/actions/workflow/status/openalexPro/openalexAPI/R-CMD-check.yaml?branch=dev&label=CI%20dev)](https://github.com/openalexPro/openalexAPI/actions/workflows/R-CMD-check.yaml?query=branch%3Adev)
[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.24514237.svg)](https://doi.org/10.5281/zenodo.24514237)
[![License:
MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Docs](https://img.shields.io/badge/docs-pkgdown-blue)](https://openalexpro.github.io/openalexAPI/)
<!-- badges: end -->

> **Beta.** openalexAPI works and is tested, and its functions and
> routes are settled; details of arguments and responses may still
> change between versions.

**openalexAPI** serves a local Parquet corpus of OpenAlex works through
a web API that answers like the [OpenAlex
API](https://api.openalex.org). You can run the same queries against
your own data that you run against OpenAlex: classic `filter=` /
`search=` URLs, OQL (OpenAlex Query Language), OQO (OpenAlex Query
Object), `group_by`, `sort` and paging. It also includes a small web
page for running queries in the browser.

Because the answers look like OpenAlex’s, the download functions of
[openalexPro](https://github.com/openalexPro/openalexPro) work against
the local server unchanged. Point `pro_query()` at it with `endpoint =`.

The corpus can come from:

- `openalexPro::pro_request_parquet()` / `pro_fetch()` downloads
- an extraction from the OpenAlex snapshot (openalexSnapshot)
- any other source with the OpenAlex works schema

It is meant for **project-sized corpora**, not the whole snapshot.

## Installation

From the openalexPro r-universe, with its dependencies. openalexPro, to
download from the server in R, is installed the same way:

``` r
install.packages(
  "openalexAPI",
  repos = c("https://openalexpro.r-universe.dev", "https://cloud.r-project.org")
)
```

The development version from GitHub:

``` r
# install.packages("pak")
pak::pak("openalexPro/openalexAPI@dev")
```

## Quick start

``` r
library(openalexAPI)

# A corpus downloaded with openalexPro, or any folder of works Parquet files
serve_corpus("my_project/parquet", port = 8000)
```

Then open <http://127.0.0.1:8000/> for the web page, or query the API:

    http://127.0.0.1:8000/works?filter=type:article,publication_year:>2015&search=coral bleaching
    http://127.0.0.1:8000/works?filter=type:article&group_by=authorships.countries
    http://127.0.0.1:8000/?oql=works where type is article and year >= 2015
    http://127.0.0.1:8000/works/W2741809807

From another R session, download a subset of the corpus with
openalexPro, exactly as from OpenAlex:

``` r
library(openalexPro)
q <- pro_query(
  entity = "works", type = "article", search = "coral bleaching",
  endpoint = "http://127.0.0.1:8000"
)
pro_fetch(q, project_folder = "subset")
```

## How it works

    classic URL or OQL --> OpenAlex /query (free) --> OQO --> DuckDB SQL --> OpenAlex-shaped JSON
    OQO                -----------------------------^  (offline)

`prepare_corpus()` (run by `serve_corpus()`) reads the Parquet files
into a cached DuckDB database. The cache holds one row per work, IDs and
DOIs normalised so they match in any form, and full-text indexes over
title, abstract and, where the corpus has them, full texts. OpenAlex’s
free `/query` endpoint translates classic URLs and OQL into an OQO, so
the query languages are exactly OpenAlex’s. `oqo_to_sql()` compiles the
OQO into SQL. An OQO sent directly runs without network access.

## What is supported

- **48 works filters:** type, year and dates (also the creation date),
  language, open access, citations and percentiles, authors and ORCIDs,
  institutions (also with their lineage), countries, funders, sources,
  ISSNs, publishers, topics down to subfields, keywords, SDGs, IDs
  (OpenAlex, DOI, PMID, PMCID), `cites` and `cited_by`. AND, OR (`a|b`),
  negation (`!a`), ranges, and `null` for “field missing” all work.
- **`group_by`** on up to three dimensions
  (`group_by=type,publication_year`), with OpenAlex’s key formats and
  rules; each group holds its groups of the next dimension under
  `groups`. `:include_unknown` is supported (first dimension).
- **Sets of works** (OQL’s “in the set (…)”): works that cite a work of
  another query, works cited by it, or works by the authors (any
  groupable column) of its works.
- **Full-text search** over title and abstract with `search`,
  `search.exact` and the `<field>.search` filters, plus searches in
  affiliation strings and author names. `search` and `fulltext.search`
  also search the full texts a corpus carries in `<prefix>_fulltext`
  columns (e.g. `policy_fulltext` from openalexImportPolicy), as
  OpenAlex searches its full texts; `has_fulltext` filters and groups by
  them. All words must match, quoted phrases must appear in order,
  proximity (`"a"~N~"b"`, `"a b"~N`) works, and wildcards work with
  `.exact`. Results are ranked by `relevance_score` (BM25).
- **Extra columns** of the corpus (`<prefix>_<name>` with a registered
  prefix, e.g. `policy_doc_type`, `overton_citation_count`) are filters
  under their own names, by type: text and lists of text (also `.search`
  and `.search.exact`), numbers (ranges, sort), true/false and dates;
  all but dates can be grouped by. Use classic URLs or OQO: OQL cannot
  name them.
- **`/links`** serves the corpus’s link table (`links/` next to the
  corpus), shaped like OpenAlex’s `/links`, with all link types and
  relations the source wrote (e.g. every related identifier of a Zenodo
  corpus), filters on `origin`, `target`, `link_type`, `relation`, and
  `group_by`.
- **Records** are returned as stored, including fields that are not
  OpenAlex’s. You can use `select`, `sort`, `per_page`, `page`, `cursor`
  and `sample`/`seed`, and look up single works by ID or DOI.

## Differences from OpenAlex

- **Local data:** counts come from the corpus, not from all of OpenAlex.
- **Search** covers title and abstract, and full text only where the
  corpus has `<prefix>_fulltext` columns; OpenAlex’s own full texts are
  not in a downloaded corpus. The stemmer folds more word forms than
  OpenAlex’s, so stemmed counts can be higher. Proximity allows up to N
  words between the terms, an approximation of OpenAlex’s.
- **Links** are those of the corpus’s link table. A corpus from
  openalexPro has none (its citations are in `referenced_works`), so
  `/links` is empty there.
- **Display names:** countries, languages and licenses use the code as
  the display name in `group_by` results (“AU” rather than “Australia”).
- **Unsupported features** get a clear HTTP 400 that names them:
  OpenAlex collections, semantic search, `group_by` with bins or
  conditions, walks with `where`, and OQL’s comparisons. 155 of
  OpenAlex’s 174 runnable OQL example queries run locally
  (`tools/oql_coverage.R`); most of the rest are pipelines.

## Corpus size and memory

<figure>
<img src="man/figures/scaling.svg"
alt="Query times, database size, build time and memory for 10,000 to 9.6 million works" />
<figcaption aria-hidden="true">Query times, database size, build time
and memory for 10,000 to 9.6 million works</figcaption>
</figure>

These figures come from `tools/benchmark.R` (75 queries covering every
feature) on parts of the OpenAlex snapshot, run on a Mac with 14 cores
and 36 GB of RAM (`tools/benchmark_scaling.csv`, figure by
`tools/plot_scaling.R`):

| Works       | Parquet | Database | Build  | Median query | Slowest query | Queries \> 1 s |
|-------------|---------|----------|--------|--------------|---------------|----------------|
| 10,000      | 0.02 GB | 0.04 GB  | 2 s    | 0.01 s       | 1.8 s         | 1 of 75        |
| 100,000     | 0.18 GB | 0.5 GB   | 14 s   | 0.04 s       | 2.5 s         | 3 of 75        |
| 1 million   | 1.6 GB  | 7 GB     | 1 min  | 0.05 s       | 4.9 s         | 3 of 75        |
| 4.9 million | 8.6 GB  | 28 GB    | 5 min  | 0.29 s       | 18 s          | 16 of 75       |
| 9.6 million | 21 GB   | 63 GB    | 13 min | 0.74 s       | 51 s          | 33 of 75       |

- **The database** (the cache built by `prepare_corpus()`) takes 3 to 7
  times the space of the Parquet files: about 7 GB per million works.
- **Queries stay fast while the database fits in memory.** Up to a
  million works the median query takes 0.05 s whatever the size. Once
  the database is larger than the RAM (here above about 5 million
  works), DuckDB reads from disk and queries get much slower. The
  slowest are long searches, `group_by` on references or keywords, and
  200 records per page with all fields.
- **Building** needs more memory than serving: about 14 GB at a million
  works. Larger corpora use all the RAM and write to temporary files on
  disk, which works but slows the build down.

Recommendations:

| Works | RAM | Disk for the cache | Use |
|----|----|----|----|
| up to 1 million | 16 GB | up to 10 GB | interactive, on a laptop |
| up to 5 million | 32 GB or more | up to 40 GB | interactive; heavy queries take seconds |
| about 10 million | 64–96 GB (estimate) | 70 GB | needs a server; on 36 GB, occasional queries only |

Put the cache (`cache_dir`) on a fast local SSD. The whole OpenAlex
snapshot (over 250 million works) is out of scope.

## Running on a server

`serve_corpus()` serves the API and the page from one process, so it can
run on a server for a group. Each release is published as a Docker
image, `ghcr.io/openalexpro/openalexapi`. With `docker/compose.yaml` and
`docker/Caddyfile`, a server needs only Docker and the Parquet files:
[Caddy](https://caddyserver.com) in front adds HTTPS with a free
certificate. The vignette’s section “Running on a server” has the steps,
plus what the server does not do (logins, more than one request at a
time).

See `vignette("openalexAPI")` for the details.
