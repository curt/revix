defmodule RevixWeb.MenuTest do
  use ExUnit.Case, async: true

  alias Revix.People.Person
  alias Revix.People.Scope
  alias RevixWeb.Menu

  setup do
    RevixWeb.Locale.put("en")
  end

  defp scope(role), do: Scope.for_person(%Person{role: role, uri: "u"})

  defp labels(scope), do: scope |> Menu.entries() |> Enum.map(& &1.label)

  defp group(scope, label) do
    scope |> Menu.entries() |> Enum.find(&(&1.label == label and Map.has_key?(&1, :entries)))
  end

  defp new_labels(scope), do: for(%{new: new} <- Menu.entries(scope), do: new.label)

  test "signed-out visitors get public pages and sign-in, without plus links" do
    assert Menu.entries(nil) == [
             %{label: "Posts", path: "/posts"},
             %{label: "Check-ins", path: "/checkins"},
             %{label: "Places", path: "/places"},
             %{label: "Traces", path: "/traces"},
             %{label: "Credits", path: "/credits"},
             %{label: "Sign in", path: "/people/signin"}
           ]
  end

  test "signed-in people get their settings and a sign-out that deletes the session" do
    assert Menu.entries(scope(:user)) == [
             %{label: "Posts", path: "/posts"},
             %{
               label: "Check-ins",
               path: "/checkins",
               new: %{label: "New check-in", path: "/checkins/new"}
             },
             %{label: "Places", path: "/places"},
             %{label: "Traces", path: "/traces"},
             %{label: "Following", path: "/following"},
             %{
               label: "Settings",
               entries: [
                 %{label: "Profile", path: "/people/settings"},
                 %{label: "Notifications", path: "/settings/notifications"},
                 %{label: "Apps", path: "/settings/apps"}
               ]
             },
             %{label: "Credits", path: "/credits"},
             %{label: "Sign out", path: "/people/signout", method: "delete"}
           ]
  end

  test "contributors may also upload traces" do
    assert new_labels(scope(:contributor)) == ["New check-in", "Upload trace"]
    assert labels(scope(:contributor)) == labels(scope(:user))
  end

  test "the owner gets every plus link and the Admin group" do
    assert new_labels(scope(:owner)) == ["New post", "New check-in", "New place", "Upload trace"]

    assert labels(scope(:owner)) ==
             ~w(Posts Check-ins Places Traces Following Settings Admin Credits) ++ ["Sign out"]

    assert group(scope(:owner), "Admin").entries == [
             %{label: "Pings", path: "/pings"},
             %{label: "Fetch", path: "/fetch"},
             %{label: "Site", path: "/settings/site"},
             %{label: "People", path: "/settings/people"},
             %{label: "Blocks", path: "/settings/blocks"},
             %{label: "Tokens", path: "/settings/tokens"}
           ]
  end

  test "labels and paths follow the current locale" do
    RevixWeb.Locale.put("fr")

    assert %{label: "Lieux", path: "/fr/places"} in Menu.entries(nil)
    assert %{path: "/fr/people/signin"} = List.last(Menu.entries(nil))
  end
end
