defmodule Revix.ApiTokensFixtures do
  @moduledoc """
  Test helpers for import API tokens.
  """

  import Revix.PeopleFixtures

  alias Revix.ApiTokens
  alias Revix.People
  alias Revix.People.Scope

  def owner_scope_fixture do
    person = person_fixture()
    {:ok, _} = People.set_person_role(person, :owner)
    Scope.for_person(People.get_person!(person.id))
  end

  @doc "Creates a token for `scope` and returns `{token, plain}`."
  def api_token_fixture(scope, attrs \\ %{}, opts \\ []) do
    attrs = Enum.into(attrs, %{"name" => "Import", "expires_in_days" => 30})
    {:ok, token, plain} = ApiTokens.create_token(scope, attrs, opts)
    {token, plain}
  end
end
