# Changelog

## openalexAPI 0.1.10

- `group_bys=a,b,c` (as OpenAlex): the works of a query counted by
  several columns, each on its own, in one request; the answer has one
  list of groups per column under `group_bys` (`group_by_key`,
  `groups`), each at most `per_page` long. Works with classic URLs,
  `oql` and `oqo`; not together with `group_by`, `sample`, `cursor` or
  `format`. Each column may end in `:include_unknown`.

- The web page has **facets** on the left, as OpenAlex: year (bars and a
  range), open access, type, topic, institution and source by default;
  **Edit facets** adds any column the corpus can group by or hides one.
  Facets can be re-arranged (drag a facet by its handle, or Move up /
  Move down in its ⋮ menu), and each can be shown as a table (tick list)
  or a histogram (bars; for numbers such as years or counts, bars in
  order with a from–to range); the browser remembers the facets, their
  order and how each is shown. Each facet’s ⋮ menu also has **Export**
  (its values and counts as CSV), **View in API** (the facet’s request,
  its query with `group_by=<column>`, in a new tab) and **Copy OQL**
  (the facet’s query as OQL, “… by ”); for a facet with ticks they use
  its query without its own filter, as the facet shows it. A tick
  filters on a value, several ticks in one facet are alternatives (or);
  a facet with ticks is counted without its own filter, so its other
  values can still be ticked. Ticks work in the Search and Builder
  modes; in OQL mode the query moves to the builder. Filter chips show
  the facets’ names for IDs (an institution’s name, not its URL).

- The web page has a new look: a top bar with the corpus’s name, a link
  to the documentation (openalexpro.github.io/openalexAPI) (its folder
  name; the page no longer shows the corpus’s path) and the number of
  works, a search box with the filters as chips (**+ Filter** adds one,
  × removes one, the filter text is one click away), and the works as a
  list (title, year, authors, source, type, citations, relevance, DOI)
  under a header with the count, Sort, Per page and Share. Changing Sort
  or Per page runs the query again. The page asks for `primary_location`
  too, for the source’s name.

## openalexAPI 0.1.9

- `group_by` takes up to three dimensions
  (`group_by=type,publication_year`, OQL `group by type, year`), with
  OpenAlex’s rules (from its source, `core/group_by/buckets.py`): each
  group holds the groups of the next dimension under `groups`,
  `per_page` and `sort` apply at every level, and cursor paging,
  true/false columns and the topic hierarchy are refused.

- Sets of works (OQL `... in the set (get works where ...)`, OQO
  `{"operator": "in", "value": <OQO>}`): works citing a work of another
  query (`referenced_works`), cited by one (`cited_by`), or sharing a
  value with its works (any `group_by` column; with `walks`, e.g. the
  works by the authors of a set). Negated and nested sets work too.
  Resolved as OpenAlex does (`query_translation/walk_exec.py`); a walk
  with `where` is refused.

- Downloads: `format=parquet` on any works query returns its works as
  one Parquet file, complete (all columns, nested ones as they are, no
  flattening), in the query’s order. At most
  `serve_corpus(download_limit = 100000)` works; a larger query is
  refused (HTTP 400) rather than cut short (`Inf`: no limit, `0`:
  downloads off). `/corpus` reports the limit; the web page’s Share menu
  offers the download.

- The web page’s **Share** menu (replacing “Copy API URL”) copies the
  query as a link to the page (it fills the form and runs the query; the
  address bar follows each query, so reloads and bookmarks keep it), as
  OQL, as an API URL, or as an OQO.

- OQL `about` (`get works about coral reefs`) runs:
  `title_abstract_keywords.search` searches title, abstract and the
  names in the works’ `keywords` (stemmed and `.exact`, with phrases,
  wildcards and proximity). Cached databases are rebuilt once.

- Full texts: text columns named `<prefix>_fulltext` (STANDARD.md S5,
  e.g. `policy_fulltext` from openalexImportPolicy) are searched by
  `search=` and `fulltext.search` (with phrases, wildcards and
  proximity), as OpenAlex searches its full texts;
  `title_and_abstract.search` does not. New filter and `group_by` column
  `has_fulltext`; `/corpus` lists the full-text columns under
  `fulltext`. Cached databases are rebuilt once (new layout).

- Extra columns (`<prefix>_<name>` with a registered prefix, STANDARD.md
  S5, e.g. `policy_doc_type`, `overton_citation_count`) are filters
  under their own names, by type: text (ignoring case) and lists of
  text, also as `<column>.search` / `.search.exact`; numbers (ranges,
  sort); true/false; dates (comparisons, sort). Text, lists, numbers and
  true/false can be grouped by. Classic URLs reach them: OpenAlex’s
  translator still returns the OQO, marking only these columns unknown
  (HTTP 400), and that OQO is used. OQL cannot name them.

- The web page has a query builder (mode **Builder**), a line editor
  with field and value pills as in OpenAlex’s Advanced search: lines
  combined with AND, “either” lines with alternatives joined by OR,
  operators and negation from the field pill; it writes an OQO (runs
  offline, extra columns included) and shows the OQL it stands for as
  you edit. Switching modes carries the query over (OQL, builder lines,
  or classic filters), translated by OpenAlex’s free `/query`. `/corpus`
  lists what each filter takes under `kinds` (text, number, date,
  boolean, id, search).

- The web page: up to three Group by menus, with each group’s groups of
  the next dimension shown under it (also for OQL `group by a, b`);
  clicking a nested group filters on it and the groups above it. **Edit
  as OQL** puts the translated OQL into the OQL box. The Sort menu
  offers the corpus’s other sortable columns (`/corpus` lists them under
  `sort`), and the search box says when full texts are searched.

- A `group_by` entry with keys this server does not handle (`bins`,
  `values`, `where`, `conditions` of OQL pipelines) is refused with HTTP
  400 instead of being grouped without them.

- [`prepare_corpus()`](https://openalexpro.github.io/openalexAPI/reference/prepare_corpus.md)
  (and so
  [`serve_corpus()`](https://openalexpro.github.io/openalexAPI/reference/serve_corpus.md))
  reports a build
  ([\#24](https://github.com/openalexPro/openalexAPI/issues/24)): why a
  cached database is not reused (no cache yet, corpus or database layout
  changed, `rebuild = TRUE`), each step with the time and the time
  elapsed (`[11:12:03 +2m 10s] full-text index (stemmed, for search)`),
  and at the end the number of works, the database size and the old
  database removed. A reused database is named. New argument
  `verbose = FALSE` builds silently.
  [`serve_corpus()`](https://openalexpro.github.io/openalexAPI/reference/serve_corpus.md)
  starts its address line with “Ready.”.

## openalexAPI 0.1.8

Security fixes; please update.

- The page’s files are served from memory on one route each. Before, the
  folder route
  ([`plumber2::api_assets()`](https://plumber2.posit.co/reference/api_assets.html),
  i.e. [`routr::resource_route()`](https://routr.data-imaginist.com/reference/resource_route.html)
  2.0.0) followed `../` in a raw request path, so any client that
  reached the server could read every file the server process can read
  (e.g. `GET /assets/../../../../etc/hosts` with `curl --path-as-is`;
  browsers clean such paths themselves).

- New argument `allowed_hosts` of
  [`serve_corpus()`](https://openalexpro.github.io/openalexAPI/reference/serve_corpus.md):
  the server answers only to these `Host` names, other requests get HTTP
  403, so other web sites cannot read a local server through DNS
  rebinding. By default a server on `127.0.0.1` (the default) answers to
  `127.0.0.1`, `localhost` and `::1` only. **Behind a reverse proxy or
  tunnel on the same machine, add the public name**,
  e.g. `allowed_hosts = c("openalex.example.org", "127.0.0.1", "localhost")`;
  a server on another `host` (e.g. `0.0.0.0`, the Docker image) still
  answers to any name.

- As in OpenAlex, `page` reaches the first 10,000 results (`page` x
  `per_page`); `cursor` paging goes further. A large `page` caused a
  slow scan or an integer overflow.

- An unexpected error (HTTP 500) answers “The server could not answer
  this request.” and writes the details (SQL, paths) to the server log
  instead of the response.

- The page is sent with a Content-Security-Policy (`default-src 'self'`,
  no framing) and `X-Content-Type-Options: nosniff`.

## openalexAPI 0.1.7

- Agent skill `openalex-api` in `inst/skills` (STANDARD P11,
  openalexPro/openalexPro_Ecosystem#7); install it with
  `openalexEcosystemCore::skill_install(which = "packages")`.

- Uses the shared helpers of openalexEcosystemCore
  (openalexPro/openalexPro_Ecosystem#8), now a dependency. IDs written
  `openalex:W…` now match like `W…` (in filters, single works and
  `/links` ends); DOIs in requests are trimmed and accept `doi: 10.…`.
  The cached database is rebuilt once (new layout version).

- Follows STANDARD 0.2 (openalexPro/openalexPro_Ecosystem#8): corpora
  may now carry bare OpenAlex IDs (`W…`); they are matched on the ID key
  as before, so URL (0.1) and bare (0.2) corpora both work. Answers keep
  OpenAlex URLs, as the OpenAlex API does.

- Requires R \>= 4.5, the ecosystem minimum
  (openalexPro/openalexPro_Ecosystem#8).

- The abstract text is rebuilt from `abstract_inverted_index` with
  `json_each()`, like
  [`openalexPro::oa_works_abstract_sql()`](https://openalexpro.github.io/openalexPro/reference/oa_works_abstract_sql.html),
  instead of a cast to `MAP`, which fails in DuckDB \>= 2.0 when
  OpenAlex repeats a word as a key. Repeated keys were already merged
  when a corpus was prepared, so the served data do not change, except
  that an empty index ([`{}`](https://rdrr.io/r/base/Paren.html)) gives
  no abstract text instead of an empty one. Cached databases are
  rebuilt.

## openalexAPI 0.1.6

- Status: beta (was alpha). openalexAPI is now on the openalexPro
  r-universe:
  `install.packages("openalexAPI", repos = c("https://openalexpro.r-universe.dev", "https://cloud.r-project.org"))`.

- New route `GET /links`: the corpus’s link table (`links/` next to the
  corpus, STANDARD.md §7), shaped like OpenAlex’s `/links`. Records come
  as stored, so all link types and relations of the source are served
  (e.g. every related identifier of an openalexImportZenodo corpus, also
  those without an OpenAlex link type) with their extra columns. Filters
  `origin`, `target` (any ID or DOI form), `link_type` (short or URL),
  `relation`, `origin_in_corpus`, `target_in_corpus`, with `|`, `!` and
  `null`; parsed locally. No work needs to be named; `group_by` on
  `link_type`, `relation` and the `*_in_corpus` flags; `sort`, `select`,
  paging. `/corpus` reports the number of links. Cached databases are
  rebuilt once.

## openalexAPI 0.1.5

- The Hive partition keys of the corpus folders (`query=a/`,
  `year=2020/`, any key at any depth, also mixed in one corpus) are now
  kept per work, with all values of a work that is in several
  partitions, and `/corpus` lists them with the number of works per
  value. They are not served as fields of the works. Follows the
  ecosystem standard (STANDARD.md L5a, L5c;
  [\#12](https://github.com/openalexPro/openalexAPI/issues/12)). Cached
  databases are rebuilt once.
- openalexPro is no longer imported (only suggested, for the tests): the
  one SQL expression used from it, the abstract text from
  `abstract_inverted_index`, is now part of openalexAPI.
- `DESCRIPTION` declares the ecosystem standard it follows
  (`Config/openalexPro/standard: 0.1`).
- [`prepare_corpus()`](https://openalexpro.github.io/openalexAPI/reference/prepare_corpus.md)
  (and so
  [`serve_corpus()`](https://openalexpro.github.io/openalexAPI/reference/serve_corpus.md))
  keeps the database in an `API` folder next to the corpus, by default,
  instead of `tools::R_user_dir("openalexAPI", "cache")`. For a corpus
  in `my_project/parquet` that is `my_project/API/`, in the project
  folder as in openalexPro. Pass `cache_dir` to keep it elsewhere;
  existing databases in the old location are not moved and are rebuilt
  once.
- When
  [`prepare_corpus()`](https://openalexpro.github.io/openalexAPI/reference/prepare_corpus.md)
  builds a new database, it deletes the databases of earlier states of
  the same corpus. Database files are now named
  `oaapi_<corpus>_<state>.duckdb`.
- [`serve_corpus()`](https://openalexpro.github.io/openalexAPI/reference/serve_corpus.md)
  failed with “`shared_home` can’t be applied to the database instance”
  when the database was still open in the R session (for example from an
  earlier, interrupted
  [`serve_corpus()`](https://openalexpro.github.io/openalexAPI/reference/serve_corpus.md)).
  It now reuses the open database.
- New CI check: a pull request fails when it breaks a MUST rule of the
  ecosystem standard.

## openalexAPI 0.1.4

- [`serve_corpus()`](https://openalexpro.github.io/openalexAPI/reference/serve_corpus.md)
  (and the Docker image) prints the addresses of the web page and the
  API when the server starts. In Docker it shows the container’s port
  (8000), not the one published on the host.

## openalexAPI 0.1.3

- Web page: it selects and offers sorts only on columns the corpus has.
  Searches on a corpus without `cited_by_count` (for example one
  imported from Zenodo or policy sources) failed with “Unknown select
  field(s)”.

## openalexAPI 0.1.2

- Snapshot corpora (openalexSnapshot, OpenAlex’s Parquet snapshot) work:
  their `abstract_inverted_index` is a JSON string, now read as a map.
  Records whose index repeats a word (about 0.6 % in the snapshot) keep
  their abstract, with the positions merged. Cached databases are
  rebuilt once.
- Building the database needs less memory: works are deduplicated only
  when the corpus has duplicates, and rows are not kept in order. A 9.6
  million work snapshot partition now builds on a 36 GB machine (13
  minutes).
- The cache key uses file times in whole seconds, so a database built
  inside a Docker image is reused when the container starts.
- Docker: each release is published as `ghcr.io/openalexpro/openalexapi`
  (amd64 and arm64). `docker/compose.yaml` runs it behind Caddy (HTTPS),
  so a server needs only Docker, two configuration files and the Parquet
  files; see the vignette. `docker/Dockerfile` builds the image from a
  checkout.
- README: query times, database size, build time and memory for 10,000
  to 9.6 million works, with recommendations.
- Tests: the online tests skip when OpenAlex’s `/query` fails with a 5xx
  (macOS CI runs failed on OpenAlex’s 504s); the server’s own errors
  still fail.

## openalexAPI 0.1.1

- Zenodo DOI (10.5281/zenodo.24514237, all versions) in `DESCRIPTION`,
  `CITATION`, `CITATION.cff` and the README.
- Tests: the server tests also run from the installed package (covr),
  and no test leaves a database connection open.

## openalexAPI 0.1.0

First version (alpha): not on r-universe, installed from GitHub.

- 15 more filters, from OpenAlex’s own OQL examples
  (`tools/oql_coverage.R`): `authorships.institutions.lineage`,
  `authorships.author.orcid`, `funders.id`, `publication_date`,
  `from_created_date` / `to_created_date`,
  `citation_normalized_percentile.value` / `.is_in_top_1_percent` /
  `.is_in_top_10_percent`, `open_access.any_repository_has_fulltext`,
  `ids.pmid`, `ids.pmcid`, `primary_location.source.issn`,
  `primary_location.source.publisher_lineage`
  (`host_organization_lineage`), `primary_topic.subfield.id`; `group_by`
  on those OpenAlex can group by.
- Search in affiliation strings and author names
  (`raw_affiliation_strings.search[.exact]`,
  `raw_author_name.search[.exact]`), and proximity search (`"a"~N~"b"`,
  chains with a distance per pair, `"a b"~N`; N up to 1000). Phrases and
  proximity in the stemmed search columns match word stems
  (`"coral reefs"` also finds “coral reef”).
- `group_by` on publisher lineage shows the publishers’ names.
- Coverage: 156 of OpenAlex’s 174 OQL example queries run locally (was
  115); the rest need collections, semantic search, multi-dimension
  `group_by`, comparisons or nested queries. Live comparison with
  OpenAlex (`tools/live_parity.R`): all 47 filter and `group_by` checks
  equal, the 5 full-text searches differ as expected (OpenAlex also
  searches full texts).
- Speed: search terms are computed once per request (temp tables)
  instead of per work. On 11,000 works a 20-term OR search went from 21
  s to 0.3 s and OpenAlex’s 114-term systematic-review example from not
  finishing to 1.7 s; all other features take under 0.35 s
  (`tools/benchmark.R`). A wildcard-only search sorted by relevance no
  longer fails.
- `group_by` matches OpenAlex in two more details, found by a live
  comparison (`tools/live_parity.R`: 29 of 33 checks equal, the 4 search
  checks differ as expected): slug keys are URL-encoded
  (`source-types/ebook%20platform`), and true/false columns list both
  values, also with count 0.
- Documentation: README,
  [`vignette("openalexAPI")`](https://openalexpro.github.io/openalexAPI/articles/openalexAPI.md),
  pkgdown site config, `CITATION` / `CITATION.cff` / `.zenodo.json`.
- [`prepare_corpus()`](https://openalexpro.github.io/openalexAPI/reference/prepare_corpus.md)
  reads a Parquet corpus into a cached DuckDB database: one row per
  work, IDs and DOIs matched in any form, the abstract as text, and
  `abstract_inverted_index` rebuilt for corpora from the JSONL path.
- [`serve_corpus()`](https://openalexpro.github.io/openalexAPI/reference/serve_corpus.md)
  serves it like the OpenAlex API (`GET /works`, `GET /works/{id}`,
  `GET /?oql=` / `?oqo=`, `POST /`, `POST /query`, `GET /corpus`), so
  openalexPro downloads from it unchanged. Classic URLs and OQL are
  translated by OpenAlex’s free `/query`; an OQO runs offline.
- [`oqo_to_sql()`](https://openalexpro.github.io/openalexAPI/reference/oqo_to_sql.md)
  compiles an OQO to DuckDB SQL: AND / OR / negation, sort, `null`
  values (field missing), and 33 of the most-used works filters.
- Full-text search over title and abstract (the corpus has no full
  text): `search` / `search.exact` and the `<field>.search[.exact]`
  filters for `fulltext`, `title_and_abstract`, `display_name` and
  `abstract`. All words must match (as in OpenAlex), quoted phrases in
  order, wildcards with `.exact`; ranked by BM25 as `relevance_score`,
  the default sort when searching. The stemmer (Porter) folds more word
  forms than OpenAlex’s, so stemmed counts can be higher; proximity
  (`"a b"~N`) is not supported.
- `group_by` (one dimension): works counted once per key, keys and
  response shape as OpenAlex’s (`group_by` with `key`,
  `key_display_name`, `count`; no `results`), sorted by count or key,
  paged; `:include_unknown` adds the works without a value. Countries,
  languages and licenses show the code as display name (OpenAlex shows
  the full name).
- A web page at `/` (`/app`, served from `inst/www`, no build step):
  search and filters or OQL, `group_by` as bars (a click narrows the
  filters to that group), records with authors and relevance, paging,
  the translated OQL, and “Copy API URL” for
  [`openalexPro::pro_fetch()`](https://openalexpro.github.io/openalexPro/reference/pro_fetch.html).
  Light and dark, phone width. The page’s files are linked with a stamp
  of their content, so a browser loads new ones after an upgrade.
- Columns whose type differs between Parquet files (e.g. a number in one
  download, text in another) are reported when the corpus is prepared;
  the columns filters compare as numbers, dates or booleans
  (`publication_year`, `cited_by_count`, `fwci`, `publication_date`,
  `is_retracted`, `is_paratext`) are converted back, with a count of
  unreadable values. Other columns are served in the common type DuckDB
  reads them as. Extra, non-OpenAlex columns are served as they are (not
  filterable).
- Parquet files that hold no works (e.g. snowball edges, collection
  `members/`) are skipped; a sample spanning pages is the same on every
  page; `GET /works/{id}` also takes a DOI and `select`.
- New package. Skeleton, DuckDB connection helper, and a recorded survey
  of how OpenAlex’s `/query` endpoint translates classic filters and
  searches into OQO (`tools/spike_translate.R`,
  `inst/extdata/oqo_translations.csv`), which defines the column
  registry.
