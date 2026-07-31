# Object transforms ("Lambda")

AetherS3 can run a function over an object's bytes as it is read, via a query
parameter on a normal GET:

```
GET /:bucket/*key?transform=<name>
```

The object is streamed through the named transform on the node handling the
request and the (rewritten) bytes are returned chunked. This is the read-side
slice of a "Lambda"-style feature — useful for on-the-fly compression, format
conversion, redaction, thumbnails, and similar.

## Built-in: gzip

`?transform=gzip` compresses the object with `:zlib` as it streams and sets
`content-encoding: gzip`:

```sh
curl 'http://host:9000/my-bucket/big.txt?transform=gzip' | gunzip
```

A client that sent `Accept-Encoding: gzip` decompresses it transparently.

## Writing a transform

A transform is an Elixir module implementing the `AetherS3.Lambda.Transform`
behaviour. It is **streaming**: it takes a lazy `Enumerable` of the object's byte
chunks and returns a lazy `Enumerable` of output chunks, so a large object is
never fully buffered.

```elixir
defmodule MyApp.Redact do
  @behaviour AetherS3.Lambda.Transform

  @impl true
  def transform(stream, _ctx) do
    Stream.map(stream, &String.replace(&1, ~r/\d{16}/, "****"))
  end

  # Optional: extra response headers (e.g. a changed content-type/encoding).
  @impl true
  def response_headers(_ctx), do: []
end
```

The second argument is a context map — `%{bucket, key, meta, params}` — where
`params` is the request's query params, so a transform can key off e.g.
`params["w"]` for a width.

## Registering transforms

Transforms are **trusted, operator-registered code** — they run in-VM with full
privileges, so they are registered in node config, never via an API. A client can
only invoke a name an operator has already registered.

```elixir
# config/config.exs (or a release config)
config :aether_s3, :transforms, %{
  "gzip"   => AetherS3.Lambda.Gzip,   # built-in, registered by default
  "redact" => MyApp.Redact
}
```

An unregistered `?transform=` name returns `400 InvalidArgument`.

## Isolation and limits

A transform runs in a separate, bounded process — not the request handler:

- It is capped by `max_heap_size` (`:transform_max_heap_words`, default ~50M
  words) and killed if it exceeds it.
- If it produces no output within `:transform_timeout_ms` (default 30 000) it is
  killed and the response is aborted.
- Output is streamed one chunk at a time with back-pressure from the socket, so a
  transform can't outrun a slow client and buffer unboundedly.

An aborted transform closes the connection without a terminating chunk (the same
way a mid-stream integrity failure aborts a verified read). Because the status is
already `200` by the time bytes flow, a transform that fails *after* the first
chunk cannot change the status code.

## Semantics

- **Authorization** is unchanged — a transform only reads an object the caller is
  already authorized to GET.
- **Conditional requests** (`If-Match` / `If-None-Match` / date variants) are
  evaluated against the *source* object before the transform runs, so a `304`/`412`
  costs only a metadata lookup.
- **No `Content-Length` or `ETag`** on a transformed response — the output length
  and hash aren't known ahead of time.
- **`Range` is ignored** for transformed reads — the full object is served (you
  can't range the transformed output without producing it).

## Not yet (future, non-breaking)

The transform interface is the same regardless of where or how a transform runs,
so these slot in later without changing it:

- **Holder-node execution** — run the transform on the node holding the blob to
  cut inter-node traffic for size-reducing transforms (thumbnails).
- **Untrusted code (WASM)** — a sandboxed executor behind the same behaviour, so
  tenants could supply functions safely.
- **Event-driven / write-path** transforms (on PUT), and a transform-derived ETag.
