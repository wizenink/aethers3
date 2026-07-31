defmodule AetherS3.Lambda.Transform do
  @moduledoc """
  Behaviour for an object-read transform ("Lambda"): a function that rewrites an
  object's bytes as it streams out of a `GET /:bucket/*key?transform=<name>`.

  Transforms are **streaming**: `transform/2` takes a lazy `Enumerable` of the
  object's byte chunks and returns a lazy `Enumerable` of output chunks. Nothing is
  forced eagerly, so a large object is never fully buffered — an author who wants
  the whole object as one binary can `Enum.into(stream, "")` themselves.

  Transforms are **trusted, operator-registered** code. They run in-VM with full
  privileges, so they are registered in node config (`:aether_s3, :transforms`),
  never via an API — a client cannot supply one. The runner
  (`AetherS3.Lambda.run/4`) still bounds a buggy transform with a timeout and a
  heap limit. Untrusted execution (WASM) is future work behind this same behaviour.

  ## Context

  `transform/2`'s second argument is a map with the request's `:bucket`, `:key`,
  the stored object `:meta`, and the query `:params`. A transform can key its
  behaviour off these (e.g. a width from `params["w"]`).
  """

  @type ctx :: %{
          bucket: String.t(),
          key: String.t(),
          meta: map(),
          params: %{optional(String.t()) => String.t()}
        }

  @doc "Rewrite the object's chunk stream. Returns the output chunk stream."
  @callback transform(Enumerable.t(), ctx()) :: Enumerable.t()

  @doc """
  Extra response headers for this transform (e.g. a changed `content-encoding` or
  `content-type`). Optional; defaults to none.
  """
  @callback response_headers(ctx()) :: [{binary(), binary()}]

  @optional_callbacks response_headers: 1
end
