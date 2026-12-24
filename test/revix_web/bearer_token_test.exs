defmodule RevixWeb.BearerTokenTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias RevixWeb.BearerToken

  defp with_header(value), do: :get |> conn("/") |> put_req_header("authorization", value)

  test "reads the token, whatever the scheme's case, without surrounding spaces" do
    assert BearerToken.get(with_header("Bearer abc")) == "abc"
    assert BearerToken.get(with_header("bEARER  abc ")) == "abc"
  end

  test "is nil without a bearer token" do
    assert BearerToken.get(conn(:get, "/")) == nil
    assert BearerToken.get(with_header("Basic abc")) == nil
    assert BearerToken.get(with_header("Bearer")) == nil
  end
end
