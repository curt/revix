defmodule Revix.Entries.CheckinStatsTest do
  use Revix.DataCase, async: true

  import Revix.EntriesFixtures
  import Revix.FollowsFixtures
  import Revix.PeopleFixtures
  import Revix.PlacesFixtures

  alias Revix.Entries.CheckinStats
  alias Revix.EntryPeople.EntryPerson
  alias Revix.People.Scope

  setup do
    %{person: person_fixture()}
  end

  defp checkin(person, attrs \\ %{}),
    do: checkin_fixture(Map.put_new(attrs, :author_uri, person.uri))

  # A check-in whose local clock read `local`, two hours ahead of UTC.
  defp checkin_at(person, local, attrs \\ %{}) do
    utc = local |> DateTime.from_naive!("Etc/UTC") |> DateTime.add(-2, :hour)
    times = %{starts_at_local: local, starts_at_utc: utc, starts_tz: "Europe/Kyiv"}
    checkin(person, Map.merge(times, attrs))
  end

  defp total(person, opts \\ []), do: CheckinStats.for_person(person, opts).total

  test "a person without check-ins has empty counts", %{person: person} do
    assert CheckinStats.for_person(person) == %{
             total: 0,
             places: 0,
             by_month: %{},
             by_country: %{},
             by_city: %{}
           }
  end

  test "counts check-ins by month, place, country and city", %{person: person} do
    cafe = place_fixture(%{country: "fr", city: "Lyon"})
    park = place_fixture(%{country: "fr", city: "Lyon"})
    beach = place_fixture(%{country: "es"})

    checkin_at(person, ~N[2026-11-30 12:00:00], %{place_uri: cafe.uri})
    checkin_at(person, ~N[2026-12-01 12:00:00], %{place_uri: cafe.uri})
    checkin_at(person, ~N[2026-12-31 12:00:00], %{place_uri: park.uri})
    checkin_at(person, ~N[2025-12-05 12:00:00], %{place_uri: beach.uri})

    assert CheckinStats.for_person(person) == %{
             total: 4,
             places: 3,
             by_month: %{~D[2025-12-01] => 1, ~D[2026-11-01] => 1, ~D[2026-12-01] => 2},
             by_country: %{"fr" => 3, "es" => 1},
             by_city: %{{"fr", nil, "Lyon"} => 3}
           }
  end

  test "cities sharing a name count apart", %{person: person} do
    for {country, secondary} <- [{"us", "il"}, {"us", "ma"}, {"gb", nil}] do
      place = place_fixture(%{country: country, secondary: secondary, city: "Springfield"})
      checkin(person, %{place_uri: place.uri})
    end

    assert CheckinStats.for_person(person).by_city == %{
             {"us", "il", "Springfield"} => 1,
             {"us", "ma", "Springfield"} => 1,
             {"gb", nil, "Springfield"} => 1
           }
  end

  test "places without a country or a row here count as unknown", %{person: person} do
    checkin(person, %{place_uri: place_fixture().uri})
    checkin(person, %{place_uri: "https://example.com/places/missing"})

    assert %{total: 2, places: 2, by_country: %{nil => 2}, by_city: cities} =
             CheckinStats.for_person(person)

    assert cities == %{}
  end

  test "counts only the person's own published, local check-ins", %{person: person} do
    checkin(person)

    checkin(person, %{published_at_utc: nil, published_at_local: nil, published_tz: nil})
    checkin(person, %{tombstoned_at: ~U[2026-12-02 00:00:00Z]})
    checkin(person, %{origin: :remote})
    post_fixture(%{author_uri: person.uri})
    checkin(person_fixture())

    assert total(person, scope: Scope.for_person(person)) == 1
  end

  describe "date bounds" do
    setup %{person: person} do
      checkin_at(person, ~N[2025-12-31 23:59:59])
      # Still 2025 in UTC.
      checkin_at(person, ~N[2026-01-01 00:00:00])
      checkin_at(person, ~N[2026-12-31 23:59:59])
      checkin_at(person, ~N[2027-01-01 00:00:00])
      :ok
    end

    test "include from and exclude until, by the local clock", %{person: person} do
      stats = CheckinStats.for_person(person, from: ~D[2026-01-01], until: ~D[2027-01-01])
      assert stats.total == 2
      assert stats.by_month == %{~D[2026-01-01] => 1, ~D[2026-12-01] => 1}
    end

    test "each work alone", %{person: person} do
      assert total(person, from: ~D[2026-01-01]) == 3
      assert total(person, until: ~D[2026-01-01]) == 1
      assert total(person) == 4
    end
  end

  test "each viewer's counts cover only what they may see", %{person: person} do
    [companion, follower, member] = for _ <- 1..3, do: person_fixture()
    follow_fixture(follower.uri, person.uri)

    checkins =
      for v <- [:public, :instance, :followers, :private], do: checkin(person, %{visibility: v})

    Repo.insert!(%EntryPerson{entry_uri: List.last(checkins).uri, person_uri: companion.uri})

    totals =
      for viewer <- [person, companion, follower, member],
          do: total(person, scope: Scope.for_person(viewer))

    assert totals == [4, 3, 3, 2]
    assert total(person, scope: nil) == 1
    assert total(person) == 1
  end
end
