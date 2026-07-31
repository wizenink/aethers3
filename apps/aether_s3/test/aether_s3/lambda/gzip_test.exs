defmodule AetherS3.Lambda.GzipTest do
  use ExUnit.Case, async: true

  alias AetherS3.Lambda.Gzip

  defp gzip(chunks), do: chunks |> Gzip.transform(%{}) |> Enum.to_list() |> IO.iodata_to_binary()

  test "compresses a single chunk to valid gzip that gunzips to the original" do
    original = "the quick brown fox jumps over the lazy dog"
    compressed = gzip([original])

    # A gzip stream starts with the magic bytes 0x1f 0x8b.
    assert <<0x1F, 0x8B, _::binary>> = compressed
    assert :zlib.gunzip(compressed) == original
  end

  test "streams multiple chunks and round-trips to the concatenation" do
    chunks = for i <- 1..50, do: "chunk-#{i}-#{String.duplicate("x", 100)}"
    original = IO.iodata_to_binary(chunks)

    assert :zlib.gunzip(gzip(chunks)) == original
  end

  test "handles an empty object" do
    assert :zlib.gunzip(gzip([])) == ""
  end

  test "actually compresses redundant data" do
    original = String.duplicate("A", 100_000)
    compressed = gzip([original])

    assert byte_size(compressed) < byte_size(original)
    assert :zlib.gunzip(compressed) == original
  end

  test "declares content-encoding: gzip" do
    assert Gzip.response_headers(%{}) == [{"content-encoding", "gzip"}]
  end
end
