defmodule Revix.Ecto.StorableText do
  @moduledoc """
  Rejects text Postgres can't store: a NUL would raise on insert.
  """

  @doc "Whether `text` can be stored or used in a query."
  def storable?(text), do: not String.contains?(text, "\0")

  @doc "Adds an error to each changed field of `fields` holding a NUL."
  def validate_storable(changeset, fields) do
    Enum.reduce(fields, changeset, fn field, changeset ->
      Ecto.Changeset.validate_change(changeset, field, &errors/2)
    end)
  end

  defp errors(field, text), do: if(storable?(text), do: [], else: [{field, "is invalid"}])
end
