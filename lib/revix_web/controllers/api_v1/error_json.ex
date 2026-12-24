defmodule RevixWeb.ApiV1.ErrorJSON do
  @moduledoc "App API error bodies: `error`, a code, and `details` where there are any."

  alias Revix.Tags.Tag

  def error(%Ecto.Changeset{} = changeset),
    do: invalid(Ecto.Changeset.traverse_errors(changeset, &translate/1))

  def error({:missing, kind, id}), do: %{error: :missing, details: %{kind: kind, id: id}}
  def error({:invalid_ids, field}), do: invalid(%{field => ["must be an array of IDs"]})

  def error({:too_many_ids, field, limit}),
    do: invalid(%{field => ["must contain at most #{limit} IDs"]})

  def error(:invalid_tags), do: invalid(%{tags: ["must be an array of names"]})

  def error({:invalid_tag, name}) do
    rule =
      "must be at most #{Tag.name_max()} characters, with a letter or digit and no control characters"

    invalid(%{tags: ["#{inspect(name)} #{rule}"]})
  end

  def error({:too_many_tags, limit}),
    do: invalid(%{tags: ["must contain at most #{limit} names"]})

  def error({:invalid_field, field, message}), do: invalid(%{field => [message]})
  def error(reason) when is_atom(reason), do: %{error: reason}

  defp invalid(details), do: %{error: :invalid, details: details}

  # Feeds, emails, federation and APIs stay English.
  defp translate({msg, opts}) do
    Enum.reduce(opts, msg, fn {key, value}, acc ->
      String.replace(acc, "%{#{key}}", fn _ -> to_string(value) end)
    end)
  end
end
