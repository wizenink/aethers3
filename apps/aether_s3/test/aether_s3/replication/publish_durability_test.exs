defmodule AetherS3.Replication.PublishDurabilityTest do
  @moduledoc """
  A write that cannot reach its write quorum must leave the previous version of
  the object intact — bytes and metadata still agreeing.
  """
  # Not async: mutates ring membership + write-quorum config, both global.
  use ExUnit.Case, async: false
  import Plug.Test

  alias AetherS3.ObjectMeta.Store, as: ObjectMeta
  alias AetherS3.Replication.Coordinator
  alias AetherS3.Storage.BlobStore

  @pt_key {AetherS3.Cluster.RingServer, :members}
  @unreachable :"nobody@127.0.0.1"

  setup do
    prev_members = :persistent_term.get(@pt_key, [Node.self()])
    prev_quorum = Application.get_env(:aether_s3, :write_quorum, 1)

    on_exit(fn ->
      :persistent_term.put(@pt_key, prev_members)
      Application.put_env(:aether_s3, :write_quorum, prev_quorum)
    end)

    n = System.unique_integer([:positive])
    {:ok, bucket: "publish-#{n}", key: "obj-#{n}"}
  end

  test "a write that misses quorum leaves the previous version untouched", ctx do
    %{bucket: bucket, key: key} = ctx

    # v1 lands normally (single member, W=1).
    assert {:ok, v1_etag, _conn} = put_object(bucket, key, "version one")

    path = BlobStore.path(bucket, key)
    assert File.read!(path) == "version one"

    # Now make the ring believe there is a second replica that does not exist,
    # and demand two acks. The peer push fails, so quorum is unreachable.
    :persistent_term.put(@pt_key, [Node.self(), @unreachable])
    Application.put_env(:aether_s3, :write_quorum, 2)

    assert {:error, :insufficient_replicas, _conn} = put_object(bucket, key, "version two")

    # The live blob still holds v1's bytes...
    assert File.read!(path) == "version one"

    # ...and the metadata still describes v1, so bytes and metadata agree.
    assert {:ok, meta} = ObjectMeta.get(bucket, key)
    assert meta.etag == v1_etag
    assert meta.size == byte_size("version one")

    # No staging file was left behind.
    assert Path.wildcard(path <> ".*.staging") == []
  end

  test "a first write that misses quorum leaves no object at all", ctx do
    %{bucket: bucket, key: key} = ctx

    :persistent_term.put(@pt_key, [Node.self(), @unreachable])
    Application.put_env(:aether_s3, :write_quorum, 2)

    assert {:error, :insufficient_replicas, _conn} = put_object(bucket, key, "never published")

    path = BlobStore.path(bucket, key)
    refute File.exists?(path)
    assert ObjectMeta.get(bucket, key) == :not_found
    assert Path.wildcard(path <> ".*.staging") == []
  end

  # Drive the real write path (Streamer.ingest reads the body off the conn).
  defp put_object(bucket, key, body) do
    conn(:put, "/#{bucket}/#{key}", body)
    |> Coordinator.put(bucket, key, "text/plain")
  end
end
