defmodule AetherS3.Plug.BucketName do
  @moduledoc """
  Rejects requests whose bucket segment could escape the blob tree.

  The bucket name is used as a literal directory component when a blob's path is
  built, so `PUT /../key` would write outside it. Nothing normalizes the request
  path before routing, so this runs ahead of everything that touches storage.

  Only path safety is checked here, not the full S3 naming rule — a cluster may
  already hold buckets created before that rule was enforced, and those must stay
  readable. `AetherS3.S3.BucketName.valid?/1` gates creation instead.
  """
  @behaviour Plug
  import Plug.Conn
  alias AetherS3.S3.BucketName
  alias AetherS3.S3.XML

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    case conn.path_info do
      [bucket | _] ->
        if BucketName.path_safe?(bucket), do: conn, else: reject(conn)

      _ ->
        conn
    end
  end

  defp reject(conn) do
    conn
    |> put_resp_content_type("application/xml")
    |> send_resp(
      400,
      XML.error("InvalidBucketName", "The specified bucket is not valid.", conn.request_path)
    )
    |> halt()
  end
end
