defmodule AetherS3.S3.BucketName do
  @moduledoc """
  Bucket-name rules, in one place because two different strictnesses are needed.

  `valid?/1` is the S3 DNS-style rule, enforced when a bucket is CREATED so we
  never mint a name clients can't address.

  `path_safe?/1` is the weaker rule enforced on EVERY request. The bucket name is
  a literal directory component in `AetherS3.Storage.BlobStore.path/2`, so a
  segment like `..` would place blobs outside the blob tree. It is deliberately
  permissive about everything else, so a cluster holding buckets that predate
  `valid?/1` can still read them.
  """

  @doc "S3 DNS-style name: 3–63 chars, lowercase alnum / hyphen / dot, alnum ends."
  @spec valid?(term()) :: boolean()
  def valid?(name) when is_binary(name) do
    String.length(name) in 3..63 and name =~ ~r/^[a-z0-9][a-z0-9.-]*[a-z0-9]$/
  end

  def valid?(_), do: false

  @doc """
  Can this name be used as a path component without escaping the blob tree?
  Rejects the relative-path segments and anything carrying a separator or NUL.
  """
  @spec path_safe?(term()) :: boolean()
  def path_safe?(name) when is_binary(name) do
    name not in ["", ".", ".."] and
      not String.contains?(name, ["/", "\\", <<0>>])
  end

  def path_safe?(_), do: false
end
