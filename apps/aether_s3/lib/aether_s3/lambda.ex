defmodule AetherS3.Lambda do
  @moduledoc """
  Registry and guarded runner for object-read transforms (see
  `AetherS3.Lambda.Transform`).

  Transforms are looked up by name from `:aether_s3, :transforms` — a
  `%{name => module}` map set in node config. An unregistered name is simply not
  available (the router answers `400`), so the feature is opt-in per name and a
  client can never name a module that wasn't registered by an operator.

  `run/4` drives a transform in a **separate, bounded process** rather than the
  request handler: the producer sets a `max_heap_size` and streams output chunks to
  the request process one at a time (a 1-deep demand/ack loop, so memory stays
  bounded and the producer is back-pressured by the socket). The request process
  owns the socket and relays each chunk with `Plug.Conn.chunk/2`. A producer that
  stalls (no chunk within `:transform_timeout_ms`), blows its heap, or crashes is
  killed and the response is aborted — the connection closes without a terminating
  chunk, the same way a mid-stream read-verify failure aborts (`Storage.Streamer`).
  """
  require Logger

  @default_timeout_ms 30_000
  # ~400 MB on a 64-bit VM (8 bytes/word); a runaway transform is killed here.
  @default_max_heap_words 50_000_000

  @doc "Module registered under `name`, or `:error` if none is."
  @spec lookup(String.t()) :: {:ok, module()} | :error
  def lookup(name) do
    Map.fetch(Application.get_env(:aether_s3, :transforms, %{}), name)
  end

  @doc "The transform's extra response headers (optional callback; `[]` if unimplemented)."
  @spec response_headers(module(), map()) :: [{binary(), binary()}]
  def response_headers(module, ctx) do
    # `function_exported?/3` reports false for a not-yet-loaded module, and a
    # registered transform module may not be loaded until it's first used — so
    # ensure it's loaded before probing for the optional callback.
    Code.ensure_loaded(module)

    if function_exported?(module, :response_headers, 1),
      do: module.response_headers(ctx),
      else: []
  end

  @doc """
  Run `module`'s transform over `stream` and relay the output to the (already
  `send_chunked`) `conn`. Returns the conn. On stall/crash the response is aborted.
  """
  @spec run(Enumerable.t(), module(), map(), Plug.Conn.t()) :: Plug.Conn.t()
  def run(stream, module, ctx, conn) do
    parent = self()
    ref = make_ref()
    timeout = Application.get_env(:aether_s3, :transform_timeout_ms, @default_timeout_ms)
    max_heap = Application.get_env(:aether_s3, :transform_max_heap_words, @default_max_heap_words)

    {pid, mon} =
      spawn_monitor(fn ->
        Process.flag(:max_heap_size, max_heap)

        try do
          module.transform(stream, ctx)
          |> Enum.each(fn chunk ->
            send(parent, {:chunk, ref, chunk})
            # Wait for the socket to accept the last chunk before producing the next.
            receive do
              {:ack, ^ref} -> :ok
            end
          end)

          send(parent, {:done, ref})
        catch
          kind, reason -> send(parent, {:failed, ref, {kind, reason}})
        end
      end)

    relay(conn, ref, pid, mon, timeout)
  end

  defp relay(conn, ref, pid, mon, timeout) do
    receive do
      {:chunk, ^ref, bytes} ->
        case Plug.Conn.chunk(conn, bytes) do
          {:ok, conn} ->
            send(pid, {:ack, ref})
            relay(conn, ref, pid, mon, timeout)

          {:error, :closed} ->
            # Client disconnected mid-stream — stop the producer.
            stop(pid, mon)
            conn
        end

      {:done, ^ref} ->
        Process.demonitor(mon, [:flush])
        conn

      {:failed, ^ref, reason} ->
        Logger.warning("transform failed mid-stream: #{inspect(reason)}")
        Process.demonitor(mon, [:flush])
        conn

      {:DOWN, ^mon, :process, ^pid, reason} ->
        # Producer died (e.g. max_heap_size kill) — abort the response.
        Logger.warning("transform producer down: #{inspect(reason)}")
        conn
    after
      timeout ->
        Logger.warning("transform timed out after #{timeout}ms — aborting")
        stop(pid, mon)
        conn
    end
  end

  defp stop(pid, mon) do
    Process.demonitor(mon, [:flush])
    Process.exit(pid, :kill)
  end
end
