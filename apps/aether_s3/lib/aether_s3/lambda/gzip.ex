defmodule AetherS3.Lambda.Gzip do
  @moduledoc """
  Built-in transform: gzip-compress an object as it streams
  (`GET /:bucket/*key?transform=gzip`). Sets `content-encoding: gzip`, so a client
  that sent `Accept-Encoding: gzip` transparently decompresses it, and
  `curl ... | gunzip` recovers the original bytes.

  Uses `:zlib` in streaming mode (deflate init with the gzip window bits), so a
  large object is compressed chunk-by-chunk without buffering the whole thing.
  Read-only and deterministic — safe to enable by default.
  """
  @behaviour AetherS3.Lambda.Transform

  # 31 = 15 (max window) + 16 (emit a gzip header/trailer, not a raw zlib stream).
  @gzip_window_bits 31
  @compression_level 6

  @impl true
  def transform(stream, _ctx) do
    Stream.transform(
      stream,
      # start: open a deflate stream in gzip mode.
      fn ->
        z = :zlib.open()
        :ok = :zlib.deflateInit(z, @compression_level, :deflated, @gzip_window_bits, 8, :default)
        z
      end,
      # each source chunk: deflate with :sync so ready output flushes without ending.
      fn chunk, z ->
        {emit(:zlib.deflate(z, chunk, :sync)), z}
      end,
      # last: :finish emits the remaining bytes + the gzip trailer.
      fn z ->
        {emit(:zlib.deflate(z, "", :finish)), z}
      end,
      # after: always release the zlib port.
      fn z ->
        :zlib.deflateEnd(z)
        :zlib.close(z)
      end
    )
  end

  @impl true
  def response_headers(_ctx), do: [{"content-encoding", "gzip"}]

  # :zlib.deflate returns iodata (a list of binaries); collapse to one binary and
  # drop empty flushes so we don't emit zero-length chunks.
  defp emit(iodata) do
    case IO.iodata_to_binary(iodata) do
      "" -> []
      bin -> [bin]
    end
  end
end
