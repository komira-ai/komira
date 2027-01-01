# search_http

An OpenSearch/Elasticsearch compatible search shim, in parts 1 and 2.

Part 1 is the wire translators. They convert the JSON and NDJSON a client sends
into the Arrow-native types of `search` and convert the results back, so
the engine sees no wire byte and has no HTTP or JSON dependency. They are pure
functions over bytes and values: no I/O, no store, no handler.

Part 2 is the request dispatcher that routes `_bulk` and `_search` to a store
(see "The dispatcher" below).

- `ndjson_bulk_to_docbatch(body, text_field)` (`bulk`) parses a `_bulk` body of
  action lines, each followed by a source line (a `delete` action has none),
  into a `BulkParse`: a `RecordBatch` of the good documents, one `BulkItem` per
  action in wire order (status 201 or 400 with an error `type` and `reason`, and
  the action `verb` the response item is keyed by), the count of committed
  documents and an `any_error` flag. Records end at every raw newline, so a
  malformed line costs its own item and no more. Every field other than the text
  field is mapped dynamically to a nullable typed column: a string is a keyword
  (STRING), an integer is INT64 and a fractional or exponent number is FLOAT64.
  The first occurrence fixes a field's type, an integer meeting a FLOAT64 field
  widens, and any other disagreement fails that document. A document fails on
  its own (a non-index action, malformed JSON, a missing or non-string text
  field, a nested object or array, a reserved key, a field named twice, a number
  out of range, too many fields, a batch past the cell budget) and the rest
  still index. Only a final action line that needs a source line and has none
  raises.
- `search_json_to_queryir(body, generation, text_field)` (`search_query`) parses
  a `_search` body into a `QueryIR`: a `match` query, or a `bool` with
  `must`/`filter` arms holding one `match` and any number of `term` and `range`
  clauses (folded into the QueryIR filter), `sort` (one key), `from`/`size`
  (bounded by the 10000-document result window), `track_total_hits`
  (`parse_track_total_hits`) and `aggs`/`aggregations` (avg, min, max, sum,
  value_count, stats and a single-field `terms`; a request with only
  aggregations or `match_all` takes the whole-split aggregation path).
  `text_field` is the index's text field and has no default: a request with
  aggregations and no `match` names no field of its own, and the engine refuses
  a QueryIR whose field is not the split's text field, so the caller of the
  QueryIR passes the real name (a caller that only inspects the parse passes
  `""`). `should`, `must_not`, a nested bool, a filter-only query (with or
  without `aggs`), `search_after`, multi-key sort, nested aggregations, an
  object that names two clauses where the DSL takes one, a key named twice,
  and the options that change the result set (`min_score`, `post_filter`,
  `collapse`, `rescore`, `terminate_after`, `slice`, `knn`, `pit`, and a
  `match` option other than `query`, `boost` and `operator: or`) are refused.
- `gate_filter_against_fastfields`, `gate_sort_against_fastfields` and
  `gate_aggs_against_fastfields` (`search_gates`) check a parsed request against
  one split's `FastFieldReader`: a filter, sort or aggregation field must be a
  fast field of a class that supports it, and a literal must match the field's
  type. They also resolve the `<field>.keyword` alias of a string field to its
  bare keyword fast field. A violation raises, so the caller can answer 400.
- `hitbatch_to_hits_envelope`, `empty_hits_envelope`, `bulk_response_envelope`,
  `bulk_response_envelope_items`, `error_envelope` and
  `agg_results_to_aggregations_object` (`envelopes`) build the response JSON
  through a `json` tree, so a `_source` blob round-trips. A non-finite
  score or aggregate renders as `null`.
- `json_response` and `ok_json` (`response`) wrap a serialized body in an
  `HttpResponse` with `content-type: application/json` and an exact
  `content-length`.

## Examples

A `_bulk` body is parsed per item: the good documents are committed, the
unsupported `create` action fails its own item (keyed by its own verb) and the
rest still index. The per-item list renders as the `_bulk` response, and an
action line with no source line raises:

```mojo module
from std.testing import assert_equal, assert_true, assert_raises
from search_http import bulk_response_envelope_items, ndjson_bulk_to_docbatch


def main() raises:
    var body = String(
        '{"index":{"_id":"a"}}\n'
        '{"body":"alpha one","status":"active","price":3}\n'
        '{"create":{"_id":"b"}}\n'
        '{"body":"alpha two"}\n'
        '{"index":{"_id":"c"}}\n'
        '{"body":"alpha three","status":"sold","price":4}\n'
    )
    var parsed = ndjson_bulk_to_docbatch(Span(body.as_bytes()), String("body"))
    assert_equal(parsed.count, 2)
    assert_equal(parsed.docbatch.num_rows(), 2)
    assert_true(parsed.any_error)
    assert_equal(len(parsed.items), 3)
    assert_equal(parsed.items[0].status, 201)
    assert_equal(parsed.items[1].status, 400)
    assert_equal(parsed.items[1].verb, String("create"))
    assert_equal(parsed.items[1].error_type, String("action_not_supported"))
    assert_equal(parsed.items[1].client_id, String("b"))
    assert_equal(parsed.items[2].client_id, String("c"))

    var response = bulk_response_envelope_items(String("docs"), parsed.items, parsed.any_error)
    assert_true(response.find('"errors":true').or_else(-1) >= 0)
    assert_true(response.find('"create":{').or_else(-1) >= 0)
    assert_true(response.find('"type":"action_not_supported"').or_else(-1) >= 0)

    var dangling = String('{"index":{"_id":"1"}}\n{"body":"x"}\n{"index":{"_id":"2"}}\n')
    with assert_raises():
        _ = ndjson_bulk_to_docbatch(Span(dangling.as_bytes()), String("body"))
```

A `_search` body becomes a `QueryIR` (field, raw query text, `from`/`size`,
sort). `track_total_hits` is read separately because it only shapes the
response, and a clause the translator refuses raises:

```mojo module
from std.testing import assert_equal, assert_false, assert_raises
from search.source import SORT_ASC
from search_http import DEFAULT_SIZE, TRACK_TOTAL_FALSE, parse_track_total_hits, search_json_to_queryir, sort_is_by_score


def main() raises:
    var request = String(
        '{"query":{"match":{"body":"quick fox"}},"sort":["price"],'
        '"from":5,"size":3,"track_total_hits":false}'
    )
    var q = search_json_to_queryir(Span(request.as_bytes()), Int64(7), String("body"))
    assert_equal(q.field_name, String("body"))
    assert_equal(q.query_text, String("quick fox"))
    assert_equal(q.generation, Int64(7))
    assert_equal(q.from_offset, 5)
    assert_equal(q.top_k, 3)
    assert_equal(q.sort_field, String("price"))
    assert_equal(Int(q.sort_order), Int(SORT_ASC))
    assert_false(sort_is_by_score(q))
    assert_equal(Int(parse_track_total_hits(Span(request.as_bytes()))), Int(TRACK_TOTAL_FALSE))

    var plain = String('{"query":{"match":{"body":"fox"}}}')
    var p = search_json_to_queryir(Span(plain.as_bytes()), Int64(0), String("body"))
    assert_equal(p.top_k, DEFAULT_SIZE)
    assert_equal(p.from_offset, 0)

    var should_clause = String('{"query":{"bool":{"should":[{"match":{"body":"fox"}}]}}}')
    with assert_raises():
        _ = search_json_to_queryir(Span(should_clause.as_bytes()), Int64(0), String("body"))
```

## Untrusted input

Both parsers read client bodies. The JSON parser refuses nesting deeper than 128
levels, and the translators add their own bounds: `MAX_BOOL_CLAUSES` (1024) on
the `must` plus `filter` clauses of a bool query, `MAX_AGGS` (100) on the
aggregations of a request, `MAX_TERMS_SIZE` (10000) on a `terms` size,
`MAX_RESULT_WINDOW` (10000) on `from` and `size` taken one at a time and then
summed, `MAX_DYNAMIC_FIELDS` (1000) on the fields a document carries and on the
union of fields across the batch, and `MAX_BATCH_CELLS` (1048576) on committed
documents times mapped fields (every committed document pads every mapped field
with a cell, so the field cap alone does not bound memory). A body that is not
valid UTF-8 is refused by the parser from its bytes. The dispatcher bounds the
body size (`max_body_bytes`); with the cell budget a `_bulk` body costs memory
in proportion to its
size.

## Differences from OpenSearch

The shim answers a request it cannot honour with a 400 where it can, and
otherwise differs as follows.

- `_bulk` indexes with the `index` action only. `create`, `update` and `delete`
  fail their item with `action_not_supported`, keyed by their own verb. The
  action `_id` is echoed in the item and is not stored: a hit carries the engine
  document id, a repeated `_id` is a new document and every success reads
  `201 created`, `_version` 1. A non-string action `_id` is replaced by the
  ordinal. A document's scalar arrays, objects, booleans and nulls are not
  mapped (an array or object fails the item; a boolean or null is kept in
  `_source` only), and a string field other than the text field is a keyword.
- `track_total_hits` as an integer is read as the default (exact up to 10000,
  `gte` above); `true` and `false` are honoured.
- For a relevance sort `max_score` is the score of the first returned row, so
  with `from` above 0 it is the top of that page and not the maximum over all
  matches; under a field sort it is `null`, and a hit keeps its match score and
  carries no `sort` array.
- Options the translator does not read and that only shape the response or the
  aggregation (`_source`, `timeout`, `terms.include`, `avg.script`, ...) are
  ignored without an error.
- A `term` or `range` literal must match the field's type: an integer literal
  on a float field, a number on a keyword field and a date string on a date
  field fail with a 400.
- `terms` bucket keys are JSON strings, also for numeric fields.
- A `terms` or metric aggregation over an empty index renders whatever
  `AggResults` the caller passes to `empty_hits_envelope`; the caller builds
  the zeroed skeleton from the requested aggregations.
- An unknown index answers like an empty one (200), not 404.
- A bool query with only `filter` arms is refused even with `aggs`: the
  whole-split path carries no filter.
- A bool arm must be an array, `term` takes the bare-value form only, and a
  `terms` query clause is not parsed.
- Response shaping that clients may require (`typed_keys`, the
  `X-Elastic-Product` header, `root_cause` in an error body) is not produced.

## The dispatcher

`SearchHttpDispatcher[Storage]` (`dispatch`) is a `http_server`
`RequestDispatcher` with two routes, `POST /<index>/_bulk` and
`POST /<index>/_search`. `Storage` is any `CloneableConditionalWriteStore` of
`objectstore`; the package names no cloud client, credential or endpoint.
The program that mounts the dispatcher builds the store and passes it to
`SearchHttpDispatcher(config, store, worker_idx, epoch_us)`. This package has no
server binary and reads no environment variable or flag: `SearchHttpConfig`
(`config`) is a plain value, built by the program from its own flags.

- `SearchHttpConfig(meta_root, key_prefix, text_field="body", node_id="",
  max_body_bytes, max_splits_per_search, max_bulk_lines)`. The catalog of index `<i>` lives
  under `<meta_root>/<i>/meta` and its split objects at
  `<key_prefix>/<i>/splits/<uuid>.split`. The constructor raises on an empty
  prefix, a prefix with an empty, `.` or `..` segment, a control byte or a
  backslash, an empty or `_source` text field, a node id over 128 bytes or
  with a byte outside `a-z A-Z 0-9 . _ -`, and a limit below 1. `node_id` is
  part of a catalog key and must be unique among the nodes that share a store.
- `_bulk` parses the body with `ndjson_bulk_to_docbatch`, builds one split of
  the good documents with `SearchSink`, writes the split object with
  `storage.put`, and only then appends its summary with
  `SearchMetastore.publish` (`search_catalog`). The append is the point
  at which the split becomes searchable. A failure between the two leaves an
  unreferenced object, never a summary naming a missing one. The catalog append
  goes to this dispatcher's own sub-lineage
  `<node_id>-<pid>-<worker_idx>`. Two writers on one sub-lineage contend on its
  compare-and-swap and can mint the same split keys, so `node_id` must differ
  between nodes (processes in separate containers can all have the same pid) and
  `worker_idx` between the dispatchers of one process. With those two true, a
  dispatcher is the sole writer of its sub-lineage.
- `_search` parses the request, reads the live splits of every sub-lineage, gates
  the filter, sort and aggregations against the first split's fast fields,
  searches each split (a split with an L0 posting slot through
  `log_index.search_l0_split`, any other through `SearchCore`), merges,
  and renders the envelope. With several splits a hit's `_id` is
  `<split-uuid>_<doc_id>`. The splits are read one at a time, so a request holds
  one split's bytes at once; the per-split results are held until the merge, and
  each is over-fetched to `from + size` rows, so a request can hold up to
  `max_splits_per_search` times that many rows. The cap is checked after the
  catalog has been listed in full.
- Split uuids. A split's object key embeds its uuid and the split `put`
  overwrites, so a key must never repeat. The uuid is the worker index
  (`worker_idx`, 0 to 255, one per dispatcher of a process), the low 56 bits of
  the install-time epoch in microseconds (the wall clock read when the
  dispatcher was built; `epoch_us` pins it) and a per-dispatcher sequence. A
  process restarted later starts its sequence at 1 again and gets a new epoch,
  so it does not reuse an earlier process's keys.

### Errors

Nothing raises out of `dispatch`; every failure is an OpenSearch-style error
envelope. A path other than the two routes is 404; a known path under any verb
but POST is 405 with `allow: POST`; an index name that is not 1 to 255 bytes of
`a-z`, `0-9`, `.`, `_`, `-` starting with a letter or digit is 400
(`invalid_index_name_exception`); a body longer than `max_body_bytes` is 413,
before it is parsed; a malformed or unsupported request is 400
(`parse_exception`); a query-string parameter other than `refresh`, `pretty`,
`human` and `error_trace` is 400 (`illegal_argument_exception`); a `_bulk` body
with more than `max_bulk_lines` non-empty lines is 413; an index with more live splits than
`max_splits_per_search` is 503 for `_search`; a failure of the store is 500 with
a fixed reason that does not carry the store's own text. A split object that
does not parse is a store failure too (500), not a request error. A 500 from
`_bulk` does not prove that nothing was indexed: if the catalog append landed and
its reply was lost, the split is searchable and a retry indexes the documents
again.

### Untrusted input

The target is matched as it arrives, with no percent-decoding: `%2e%2e` is the
name `%2e%2e`, which is refused, and `%2F` does not split a segment. The query
string is cut off at the first `?` and read only to refuse a parameter that
would change the answer (`size`, `from`, `q`, `sort`, `_source`,
`rest_total_hits_as_int` and any other name outside the allowed four); no value
is used. `split_path` accepts only
`/seg/seg` with an optional trailing `/`: a missing leading slash, an empty
segment, more than 8 segments or a path over 4096 bytes has no route.
`strip_query`, `split_path` and `unsupported_query_param` make one pass over the
target, and `split_path` stops at the limits above, so their cost is linear in
the target. The body is in memory when the dispatcher sees it, so the server's
own read limit (and its request-line limit) must be at or below
`max_body_bytes`; the dispatcher's check is a second line of defence. A `_bulk`
body is also bounded by its line count (`max_bulk_lines`), because a failed item
costs far more memory than the bytes of its line.

### What clients should not expect

Only `POST /<index>/_bulk` and `POST /<index>/_search` exist. These are not
served and answer 404 or 405: `/_bulk` without an index (the index is not read
from the action lines), `GET` or `PUT` on `_search` and `_bulk`, `GET /`,
`/_cluster/health`, `HEAD`, `PUT` or `GET` on `/<index>`, `_msearch`, and
multi-index or wildcard targets (`a,b`, `_all`, `logs-*`; refused as an invalid
index name). Errors are shaped like OpenSearch's but their `type` strings are
this package's (`parse_exception` for every request error, `not_found` for an
unknown path) and there is no `root_cause`.

## Not here

A server binary, TLS and authentication. The program that serves the dispatcher
owns them, and the store.
