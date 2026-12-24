defmodule RevixWeb.ApiV1.PersonJSON do
  @moduledoc "App API bodies for people."

  alias RevixWeb.CanonicalRoutes

  def show(%{person: person}), do: data(person)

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
