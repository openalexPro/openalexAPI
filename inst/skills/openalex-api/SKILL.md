---
name: openalex-api
description: Serve a local Parquet corpus of OpenAlex works as an OpenAlex-compatible web API with openalexAPI — serve_corpus(), prepare_corpus(), oqo_to_sql() — answering classic filter/search URLs, OQL, OQO, group_by, single works and /links like api.openalex.org, plus a web page for queries. Use when the user wants to query a downloaded corpus over HTTP, point openalexPro (pro_query(endpoint = ...)) at local data, run OpenAlex queries offline, share a corpus with a group on a server or with the Docker image, size RAM and disk for a corpus, or asks why a query is refused (HTTP 400) or counts differ from OpenAlex.
---

# openalexAPI: a corpus as a local OpenAlex API

openalexAPI reads a folder of works Parquet files (from openalexPro, a snapshot
extraction or any source with the OpenAlex works schema) into a cached DuckDB
database and serves it like the OpenAlex `/works` API. Meant for project-sized
corpora (up to a few million works), not the whole snapshot.

## Serve

```r
library(openalexAPI)
serve_corpus("my_project/parquet", port = 8000)   # blocks the R session
```

Keep working in R by serving in the background:

```r
srv <- callr::r_bg(function() openalexAPI::serve_corpus("my_project/parquet", port = 8000))
srv$kill()
```

`serve_corpus(corpus, port = 8000L, host = "127.0.0.1", api_key = NULL,
root = "https://api.openalex.org", block = TRUE, allowed_hosts = NULL, ...)`;
`...` goes to `prepare_corpus()` (e.g. `cache_dir`, `rebuild`, `verbose`). A build reports why it
runs and each step with the elapsed time; `verbose = FALSE` silences it.

- `host = "127.0.0.1"` (default) serves only this computer. Any other host
  (e.g. `"0.0.0.0"`) opens the corpus to the network, with a warning and no
  access control. Requests are handled one at a time.
- `api_key` is an OpenAlex key string passed on for translation requests that
  bring none. Not needed: translation is free.
- `allowed_hosts`: the `Host` names it answers to; others get HTTP 403 (against
  DNS rebinding). Default: loopback names when `host` is loopback, any
  otherwise. Behind a reverse proxy or tunnel (Caddy, cloudflared) on the same
  machine, add the public name: `allowed_hosts = c("openalex.example.org",
  "127.0.0.1", "localhost")`.
- `page` reaches the first 10,000 results (as OpenAlex); use `cursor` beyond.
- `download_limit` (default 100,000): most works one `format=parquet`
  download may hold; more is a 400, not a cut file. `Inf` no limit, `0` off.
  Writing blocks other requests (~20,000 works/s).

## Prepare (optional)

```r
db <- prepare_corpus("my_project/parquet")           # path of the DuckDB file
prepare_corpus("my_project/parquet", rebuild = TRUE)
```

`serve_corpus()` calls it. The database is cached in `cache_dir`, default an
`API/` folder next to the corpus (`my_project/API/`), and rebuilt only when the
Parquet files change (paths, sizes, modification times) or a new openalexAPI
version changes the layout; older databases of the same corpus are deleted.
Build ahead of time for large corpora.

- Only files holding works (`id` plus `title` or `display_name`) are read;
  others (snowball edges, collection `members/`) are skipped with a message.
- One row per work; Hive partition keys (`query=`, `year=`, any key and depth)
  are kept per work and listed by `/corpus`, not served as work fields.
- IDs and DOIs match in any form (`https://openalex.org/W1`, `W1`,
  `openalex:W1`; `https://doi.org/10.…`, `doi:10.…`, `10.…`).
- The link table `links/` next to the corpus (STANDARD §7) is served by `/links`.

## Query

```
http://127.0.0.1:8000/                     web page (/app)
/works?filter=type:article,publication_year:>2015&search=coral bleaching
/works?filter=type:article&group_by=authorships.countries
/works?filter=type:article&group_bys=publication_year,type   each column on its own
/works/W2741809807                         any ID form or a DOI
/?oql=works where type is article and year >= 2015
POST /  with {"oqo": ..., "per_page": 10, "select": "id,display_name"}
/links?filter=link_type:citation           link table, group_by on link_type, relation
/corpus                                    what is served, partition keys
```

Classic URLs and OQL are translated to OQO by OpenAlex's free `/query`
endpoint (needs the network, no credits); an OQO runs fully offline. Each
response shows what ran in `meta.x_query`. Answers carry full OpenAlex URLs as
IDs, like the real API, whatever form the corpus stores.

## With openalexPro

```r
library(openalexPro)
ep <- "http://127.0.0.1:8000"
pro_fetch(
  pro_query(entity = "works", type = "article", search = "coral bleaching", endpoint = ep),
  project_folder = "subset"
)
```

The web page's **Share** menu (API URL) gives a URL ready for this.

## Compiler

`oqo_to_sql(oqo, con, columns = NULL)` shows the DuckDB SQL an OQO becomes
(`where`, `order`, `group`, `score`, `prelude`). For inspection; to run
queries, use the server.

## Server and Docker

Image `ghcr.io/openalexpro/openalexapi`; `docker/compose.yaml` with
`docker/Caddyfile` puts Caddy (HTTPS) in front. Environment:
`OAAPI_CORPUS_DIR` (corpus folder), `OAAPI_DOMAIN`, `OPENALEX_API_KEY`
(optional). Build the database once with
`docker compose run --rm openalexapi prepare`, then `docker compose up -d`.
No logins, one request at a time. See `vignette("openalexAPI")`.

## Settings and keys

openalexAPI registers no settings or keyring entries in openalexEcosystemCore;
`api_key` and the Docker environment variables are its only configuration.

## Pitfalls

- Counts come from the corpus, not all of OpenAlex. Search covers title and
  abstract, plus full text where the corpus has `<prefix>_fulltext` columns
  (e.g. `policy_fulltext`; `has_fulltext` filters them); the stemmer folds
  more forms than OpenAlex's. Full texts make the database (and RAM) larger.
- Refused with HTTP 400 (named in the message): collections, semantic search,
  `group_by` with bins or conditions, walks with `where`, OQL comparisons.
- `group_by` display names for countries, languages and licenses are codes.
- Extra columns `<prefix>_<name>` (registered prefix, e.g. `policy_doc_type`)
  are filters, `.search`, sort and `group_by` keys by type; use classic URLs
  or OQO, not OQL (OpenAlex's parser rejects unknown fields).
- An openalexPro corpus has no `links/`, so `/links` is empty (citations are in
  `referenced_works`).
- Extra non-OpenAlex columns are served and selectable but not filterable.
- The database takes 3–7 times the Parquet size (about 7 GB per million works);
  building needs about 14 GB RAM per million works. Put `cache_dir` on a fast SSD.

## Related skills

- `openalex-serve-corpus` (the short version), `openalex-build-corpus` (make the
  corpus to serve), `openalex-snowball-search`, `openalex-start`.
- `openalex-ecosystemcore` for settings, keys and installing skills.
