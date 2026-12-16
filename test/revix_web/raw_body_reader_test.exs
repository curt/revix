defmodule RevixWeb.RawBodyReaderTest do
  use ExUnit.Case, async: true

  alias RevixWeb.RawBodyReader

  defp json_conn(body) do
    :post
    |> Plug.Test.conn("/inbox", body)
    |> Plug.Conn.put_req_header("content-type", "application/json")
  end

  defp parse(conn, length) do
    opts =
      Plug.Parsers.init(
        parsers: [:json],
        json_decoder: Jason,
        body_reader: {RawBodyReader, :read_body, []},
        length: length
      )

    Plug.Parsers.call(conn, opts)
  end

  test "keeps the raw body it reads" do
    conn = parse(json_conn(~s({"a":1})), 1_000)

    assert conn.assigns.raw_body == ~s({"a":1})
    assert conn.body_params == %{"a" => 1}
  end

  test "lets an oversized body become a 413" do
    error =
      assert_raise Plug.Parsers.RequestTooLargeError, fn ->
        parse(json_conn(~s({"a":"#{String.duplicate("x", 100)}"})), 10)
      end

    assert Plug.Exception.status(error) == 413
  end

  test "passes through a partial read without keeping it" do
    assert {:more, _partial, conn} =
             RawBodyReader.read_body(json_conn("0123456789abc"), length: 5, read_length: 5)

    refute Map.has_key?(conn.assigns, :raw_body)
  end
end
