defmodule RevixWeb.ImportJSON do
  @moduledoc "Response bodies for `RevixWeb.ImportController`."

  alias Revix.Media.Image
  alias Revix.Tags.Tag

  def written(status, %Image{id: id}), do: %{status: status, id: id}

  def written(status, object),
    do: %{status: status, id: object.id, uri: object.uri, url: object.url}

  def error(%Ecto.Changeset{} = changeset) do
    errors = Ecto.Changeset.traverse_errors(changeset, &RevixWeb.CoreComponents.translate_error/1)
    %{error: :invalid, errors: errors}
  end

  def error({:invalid_ids, field}),
    do: %{error: :invalid, errors: %{field => ["must be an array of IDs"]}}

  def error({:too_many_ids, field, limit}),
    do: %{error: :invalid, errors: %{field => ["must contain at most #{limit} IDs"]}}

  def error(:invalid_tags),
    do: %{error: :invalid, errors: %{tags: ["must be an array of names"]}}

  def error({:invalid_tag, name}) do
    rule =
      "must be at most #{Tag.name_max()} characters, with a letter or digit and no control characters"

    %{error: :invalid, errors: %{tags: ["#{inspect(name)} #{rule}"]}}
  end

  def error({:too_many_tags, limit}),
    do: %{error: :invalid, errors: %{tags: ["must contain at most #{limit} names"]}}

  def error({:not_for_notes, field}),
    do: %{error: :invalid, errors: %{field => ["are not taken by notes"]}}

  def error(:invalid_avatar),
    do: %{error: :invalid, errors: %{avatar: ["must be an uploaded file"]}}

  def error({:missing, kind, id}), do: %{error: :missing, kind: kind, id: id}
  def error(reason), do: %{error: reason}
end
