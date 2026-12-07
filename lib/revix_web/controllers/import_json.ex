defmodule RevixWeb.ImportJSON do
  @moduledoc "Response bodies for `RevixWeb.ImportController`."

  alias Revix.Media.Image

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

  def error({:missing, kind, id}), do: %{error: :missing, kind: kind, id: id}
  def error(reason), do: %{error: reason}
end
