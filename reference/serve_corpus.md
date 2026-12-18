# Serve a corpus as an OpenAlex-compatible API

Prepares the corpus (see
[`prepare_corpus()`](https://openalexpro.github.io/openalexAPI/reference/prepare_corpus.md))
and serves it like the OpenAlex API, so
`openalexPro::pro_query(endpoint = "http://127.0.0.1:8000")` and the
download functions of openalexPro work against it unchanged:

## Usage

``` r
serve_corpus(
  corpus,
  port = 8000L,
  host = "127.0.0.1",
  api_key = NULL,
  root = "https://api.openalex.org",
  block = TRUE,
  allowed_hosts = NULL,
  download_limit = 1e+05,
  ...
)
```

## Arguments

- corpus:

  Directory with the corpus Parquet files.

- port, host:

  Where to serve. The default host is only reachable from this computer;
  another host makes the corpus (and translation with `api_key`)
  available to the network.

- api_key:

  OpenAlex API key for translation requests that bring none. Not needed:
  translation is free.

- root:

  The OpenAlex API used for translation.

- block:

  Block the R session while serving.

- allowed_hosts:

  Host names the server answers to (the `Host` header, without port);
  other requests get HTTP 403. This stops other web sites from reading a
  local server through DNS rebinding. The default, `NULL`, allows
  `127.0.0.1`, `localhost` and `::1` when `host` is one of them, and any
  name otherwise. Behind a reverse proxy or tunnel on the same machine,
  add the public name, e.g.
  `c("openalex.example.org", "127.0.0.1", "localhost")`. `"*"` allows
  any name.

- download_limit:

  Most works one download (`format=parquet`) may hold; a query with more
  is refused (HTTP 400) rather than cut short. `Inf`: no limit; `0`:
  downloads off. A download is written to a temporary file first, so it
  needs disk space and time on the server.

- ...:

  Passed to
  [`prepare_corpus()`](https://openalexpro.github.io/openalexAPI/reference/prepare_corpus.md).

## Value

The plumber2 api object, invisibly.

## Details

- `GET /works?filter=...&sort=...&per_page=...&cursor=...`, also with
  `group_by=` (up to three dimensions, nested as in OpenAlex;
  `:include_unknown` shows works without a value as the group
  `unknown`), or `group_bys=a,b` (each column counted on its own, as
  OpenAlex: one list of groups per column under `group_bys`)

- `GET /works/{id}` (any ID form, or a DOI)

- `GET /?oql=...` and `GET /?oqo=...`, `POST /` with `oqo` or `oql` and
  the view parameters `select`, `sort`, `per_page`, `page`, `cursor`

- `GET /links?filter=...`: the corpus's link table (`links/` next to
  `corpus`), shaped like OpenAlex's `/links`. Filters `origin`, `target`
  (any ID form, or a DOI), `link_type` (`part` or the full URL),
  `relation`, `origin_in_corpus`, `target_in_corpus`; `|` for any of
  several values, `!` to negate, `null` for missing. Unlike OpenAlex, no
  work needs to be named, and `group_by` takes `link_type`, `relation`
  or the `*_in_corpus` flags. Records are returned as stored, with all
  their columns (e.g. `relation`, which OpenAlex does not return)

- `POST /query`: forwarded to OpenAlex (translation)

- `GET /corpus`: what is served (filters, group_by columns) and the
  partition keys of the corpus folders with the number of works per
  value

- `/`: a web page for running queries in the browser (`/app`)

Classic URLs and OQL are translated to OQO by OpenAlex's free `/query`
endpoint (the network is needed, no credits are spent); an OQO runs
fully offline. Requests are handled one at a time.
