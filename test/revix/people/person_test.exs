defmodule Revix.People.PersonTest do
  use Revix.DataCase, async: true

  import Revix.PeopleFixtures

  alias Revix.People.Person

  defp opts,
    do: [
      uri_fn: &"https://revix.test/people/#{&1}",
      url_fn: fn id, _username -> "https://revix.test/@#{id}" end
    ]

  describe "import_changeset/3" do
    test "makes no keys or addresses for invalid attributes" do
      changeset = Person.import_changeset("PERSoN11111", %{"email" => "nope"}, opts())

      refute changeset.valid?
      refute Map.has_key?(changeset.changes, :private_key)
      refute Map.has_key?(changeset.changes, :uri)
    end

    test "refuses an email someone has" do
      person_fixture(%{email: "ada@example.com"})

      changeset = Person.import_changeset("PERSoN11111", %{"email" => "ada@example.com"}, opts())

      assert %{email: ["has already been taken"]} = errors_on(changeset)
    end
  end
end
