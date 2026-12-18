# Prepare a Parquet corpus for serving

Reads all Parquet files below `corpus` into one DuckDB database file:
one row per work (duplicates across partitions removed), with helper
columns for ID and DOI matching and the abstract as text. The Hive
partition keys of the folders (`query=a/`, `year=2020/`, any key and
depth) are kept per work, with all values of a work that is in several
partitions; they are listed by the `/corpus` route, not served as fields
of the works. The database is cached and reused while the corpus files
are unchanged (same paths, sizes and modification times). When a new
database is built, the databases of earlier states of the same corpus in
`cache_dir` are deleted.

## Usage

``` r
prepare_corpus(
  corpus,
  rebuild = FALSE,
  cache_dir = file.path(dirname(corpus), "API"),
  verbose = TRUE
)
```

## Arguments

- corpus:

  Directory with the corpus Parquet files (searched recursively).

- rebuild:

  Rebuild the database even if a cached one exists.

- cache_dir:

  Where the database files are kept. Defaults to an `API` folder next to
  `corpus`, i.e. in the project folder (as in openalexPro), so the
  database stays with the corpus it was built from.

- verbose:

  Report each step of a build with the time and the time elapsed since
  the build started (a large corpus takes minutes to hours), and why a
  cached database is not reused. `FALSE` builds silently.

## Value

The path of the DuckDB database file, invisibly.

## Details

The corpus can come from
[`openalexPro::pro_request_parquet()`](https://openalexpro.github.io/openalexPro/reference/pro_request_parquet.html)
(keeps `abstract_inverted_index` and adds `abstract`), from the JSONL
path (only `abstract`), from a snapshot extraction, or from any source
with the OpenAlex works schema.

The link table of the ecosystem standard, `links/` next to `corpus` (all
`*.parquet` below it), is read into a second table and served by
`/links`. Without it, `/links` has no rows.
