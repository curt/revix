defmodule RevixWeb.ApiV1.PersonJSON do
  @moduledoc "App API bodies for people."

  alias RevixWeb.CanonicalRoutes

  def show(%{person: person}), do: data(person)

  def page(%{people: people, next_cursor: next_cursor}),
    do: %{people: Enum.map(people, &data/1), next_cursor: next_cursor}

  @doc "Nil for someone whose profile isn't stored here."
  def data(nil), do: nil

  def data(person) do
    %{
      id: person.id,
      uri: person.uri,
      url: person.url,
      username: person.username,
      display_name: person.display_name,
      avatar_url: CanonicalRoutes.avatar_url(person),
      role: person.role
    }
  end
end
