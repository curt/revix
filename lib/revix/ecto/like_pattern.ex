defmodule Revix.Ecto.LikePattern do
  @moduledoc """
  `LIKE`/`ILIKE` patterns that match user text literally, `%` and `_` included.
  """

  @doc "A pattern matching values that contain `text`."
  def contains(text) when is_binary(text),
    do: "%" <> String.replace(text, ["\\", "%", "_"], &("\\" <> &1)) <> "%"
end
