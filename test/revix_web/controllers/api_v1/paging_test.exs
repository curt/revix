defmodule RevixWeb.ApiV1.PagingTest do
  use ExUnit.Case, async: true

  alias RevixWeb.ApiV1.Paging

  @at ~U[2026-12-01 12:00:00Z]

  defp row(n), do: %{id: String.duplicate("#{n}", 11), published_at_utc: DateTime.add(@at, -n)}

  defp encoded(text), do: %{"cursor" => Base.url_encode64(text, padding: false)}

  test "limits run from 1 to 100; anything else is 50" do
    for {given, limit} <- [{"1", 1}, {"100", 100}, {"0", 50}, {"101", 50}, {"-1", 50}] do
      assert Paging.limit(%{"limit" => given}) == limit
    end

    for given <- ["x", "1x", "", ["1"], %{"a" => "1"}] do
      assert Paging.limit(%{"limit" => given}) == 50
    end

    assert Paging.limit(%{}) == 50
  end

  test "a page within the limit is the last" do
    assert Paging.page([], 2) == {[], nil}
    assert Paging.page([row(1), row(2)], 2) == {[row(1), row(2)], nil}
  end

  test "a page with a row to spare ends in a cursor to its last row" do
    assert {[_, last] = page, cursor} = Paging.page([row(1), row(2), row(3)], 2)

    assert page == [row(1), row(2)]
    assert Paging.cursor(%{"cursor" => cursor}) == {:ok, {last.published_at_utc, last.id}}
    assert cursor == URI.encode_www_form(cursor)
  end

  test "no cursor is the first page" do
    assert Paging.cursor(%{}) == {:ok, nil}
  end

  test "entries from before 1970 page too" do
    old = %{row(1) | published_at_utc: ~U[1969-07-20 20:17:40Z]}
    {_page, cursor} = Paging.page([old, row(2)], 1)

    assert Paging.cursor(%{"cursor" => cursor}) == {:ok, {old.published_at_utc, old.id}}
  end

  test "anything else is an error on the field" do
    for params <- [
          %{"cursor" => ""},
          %{"cursor" => "not base64!"},
          %{"cursor" => ["x"]},
          encoded("nonsense"),
          encoded("1764590400"),
          encoded("1764590400:short"),
          encoded("1764590400:11111111111:more"),
          encoded("1764590400x:11111111111"),
          encoded(":11111111111"),
          # Year -1, which Postgres would read as another date or refuse.
          encoded("-62200000000:11111111111"),
          encoded("99999999999999:11111111111"),
          encoded(<<255, 58, 255>>)
        ] do
      assert Paging.cursor(params) ==
               {:error, {:invalid_field, :cursor, "must be a next_cursor from this list"}}
    end
  end
end
