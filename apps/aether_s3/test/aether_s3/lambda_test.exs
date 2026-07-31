defmodule AetherS3.LambdaTest do
  use ExUnit.Case, async: false
  import Plug.Test
  import Plug.Conn

  alias AetherS3.Lambda

  # A transform that upper-cases each chunk (and declares a header).
  defmodule Upcase do
    @behaviour AetherS3.Lambda.Transform
    @impl true
    def transform(stream, _ctx), do: Stream.map(stream, &String.upcase/1)
    @impl true
    def response_headers(_ctx), do: [{"x-test", "up"}]
  end

  # A transform with no response_headers/1 callback.
  defmodule Bare do
    @behaviour AetherS3.Lambda.Transform
    @impl true
    def transform(stream, _ctx), do: stream
  end

  # A transform that never yields — used to prove the timeout kills a runaway.
  defmodule Hang do
    @behaviour AetherS3.Lambda.Transform
    @impl true
    def transform(_stream, _ctx), do: Stream.repeatedly(fn -> Process.sleep(60_000) end)
  end

  setup do
    prev = Application.get_env(:aether_s3, :transforms)
    Application.put_env(:aether_s3, :transforms, %{"upcase" => Upcase})

    on_exit(fn ->
      case prev do
        nil -> Application.delete_env(:aether_s3, :transforms)
        v -> Application.put_env(:aether_s3, :transforms, v)
      end
    end)

    :ok
  end

  describe "lookup/1" do
    test "returns a registered module" do
      assert Lambda.lookup("upcase") == {:ok, Upcase}
    end

    test "errors on an unregistered name" do
      assert Lambda.lookup("nope") == :error
    end
  end

  describe "response_headers/2" do
    test "returns the transform's headers" do
      assert Lambda.response_headers(Upcase, %{}) == [{"x-test", "up"}]
    end

    test "defaults to [] when the callback is not implemented" do
      assert Lambda.response_headers(Bare, %{}) == []
    end
  end

  describe "run/4" do
    defp chunked_conn do
      conn(:get, "/b/k") |> send_chunked(200)
    end

    test "relays the transformed chunks to the socket" do
      conn = Lambda.run(["ab", "cd", "ef"], Upcase, %{}, chunked_conn())
      assert conn.resp_body == "ABCDEF"
    end

    test "an empty output produces an empty (valid) chunked body" do
      conn = Lambda.run([], Bare, %{}, chunked_conn())
      assert conn.resp_body == ""
    end

    test "a stalled transform is killed at the timeout and returns without hanging" do
      prev = Application.get_env(:aether_s3, :transform_timeout_ms)
      Application.put_env(:aether_s3, :transform_timeout_ms, 100)

      on_exit(fn ->
        case prev do
          nil -> Application.delete_env(:aether_s3, :transform_timeout_ms)
          v -> Application.put_env(:aether_s3, :transform_timeout_ms, v)
        end
      end)

      t0 = System.monotonic_time(:millisecond)
      conn = Lambda.run(["x"], Hang, %{}, chunked_conn())
      elapsed = System.monotonic_time(:millisecond) - t0

      # Returned promptly (well under the transform's 60s sleep), body empty/aborted.
      assert elapsed < 2_000
      assert conn.state == :chunked
    end
  end
end
