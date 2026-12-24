defmodule Revix.Entries.CheckinStats do
  @moduledoc """
  Counts one person's check-ins, as a given viewer may see them.
  """

  import Ecto.Query
  import Revix.Entries.Query

  alias Revix.Entries.Entry
  alias Revix.People.Person
  alias Revix.Places.Place
  alias Revix.Repo

  @empty %{total: 0, by_month: %{}, by_country: %{}, by_city: %{}}

  @doc """
  Counts `person`'s published check-ins:

  - `:total`, and `:places`, the distinct places among them
  - `:by_month`, keyed by the month's first day
  - `:by_country`, keyed by country code, or nil when unknown
  - `:by_city`, keyed by `{country, secondary, city}`, without unknown cities

  `opts` accepts:

  - `:scope` - the viewer; without one, only public check-ins count
  - `:from` and `:until` - dates; `until` itself is excluded

  Months and dates go by the clock where each check-in happened.
  """
  def for_person(%Person{uri: uri}, opts \\ []) do
    rows =
      Entry
      |> local_checkins()
      |> published_checkins()
      |> where([e], e.author_uri == ^uri)
      |> audience(Keyword.get(opts, :scope))
      |> maybe_from(Keyword.get(opts, :from))
      |> maybe_until(Keyword.get(opts, :until))
      |> count_by_month_and_place()
      |> Repo.all()

    rows
    |> Enum.reduce(@empty, &add_row/2)
    |> Map.put(:places, rows |> Enum.uniq_by(& &1.place_uri) |> length())
  end

  defp maybe_from(query, nil), do: query

  defp maybe_from(query, %Date{} = from),
    do: where(query, [e], e.starts_at_local >= ^midnight(from))

  defp maybe_until(query, nil), do: query

  defp maybe_until(query, %Date{} = until),
    do: where(query, [e], e.starts_at_local < ^midnight(until))

  defp midnight(date), do: NaiveDateTime.new!(date, ~T[00:00:00])

  # One query, so the counts always agree with each other.
  defp count_by_month_and_place(query) do
    from e in query,
      left_join: p in Place,
      on: p.uri == e.place_uri,
      group_by: [selected_as(:month), e.place_uri, p.country, p.secondary, p.city],
      select: %{
        month: selected_as(fragment("date_trunc('month', ?)::date", e.starts_at_local), :month),
        place_uri: e.place_uri,
        country: p.country,
        secondary: p.secondary,
        city: p.city,
        count: count()
      }
  end

  defp add_row(%{count: count} = row, stats) do
    %{
      total: stats.total + count,
      by_month: add(stats.by_month, row.month, count),
      by_country: add(stats.by_country, row.country, count),
      by_city: add_city(stats.by_city, row)
    }
  end

  defp add_city(counts, %{city: nil}), do: counts

  defp add_city(counts, row),
    do: add(counts, {row.country, row.secondary, row.city}, row.count)

  defp add(counts, key, count), do: Map.update(counts, key, count, &(&1 + count))
end
