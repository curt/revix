defmodule RevixWeb.ApiV1.Paging do
  @moduledoc """
  Pages for app API lists ordered by `published_at_utc`, then `id`, latest
  first: their `limit` and `cursor` parameters, and the cursor to what
  follows a page. Clients treat cursors as opaque.
  """

  alias Revix.Ecto.Base58Id

  @default_limit 50

  @doc "The `limit` asked for, from 1 to 100; otherwise #{@default_limit}."
  def limit(%{"limit" => limit}) when is_binary(limit),
    do: limit |> Integer.parse() |> allowed_limit()

  def limit(_params), do: @default_limit

  defp allowed_limit({limit, ""}) when limit in 1..100, do: limit
  defp allowed_limit(_parsed), do: @default_limit

  @doc """
  `{:ok, {published_at_utc, id}}` from `cursor`, `{:ok, nil}` without one, or
  an error `RevixWeb.ApiV1.ErrorJSON` explains.
  """
  def cursor(%{"cursor" => cursor}) when is_binary(cursor) do
    with {:ok, text} <- Base.url_decode64(cursor, padding: false),
         [seconds, id] <- String.split(text, ":"),
         {seconds, ""} <- Integer.parse(seconds),
         {:ok, %{year: year} = at} when year > 0 <- DateTime.from_unix(seconds),
         {:ok, id} <- Base58Id.cast(id) do
      {:ok, {at, id}}
    else
      _ -> invalid_cursor()
    end
  end

  def cursor(%{"cursor" => _cursor}), do: invalid_cursor()
  def cursor(_params), do: {:ok, nil}

  defp invalid_cursor,
    do: {:error, {:invalid_field, :cursor, "must be a next_cursor from this list"}}

  @doc """
  The first `limit` of `rows`, and the cursor to the rest, nil when there is
  none. Fetch `limit + 1` rows, so the last page is known as such.
  """
  def page(rows, limit), do: rows |> Enum.split(limit) |> with_cursor()

  defp with_cursor({page, []}), do: {page, nil}
  defp with_cursor({page, _rest}), do: {page, page |> List.last() |> encode()}

  defp encode(%{published_at_utc: at, id: id}),
    do: Base.url_encode64("#{DateTime.to_unix(at)}:#{id}", padding: false)
end
