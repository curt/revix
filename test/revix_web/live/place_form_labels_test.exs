defmodule RevixWeb.PlaceFormLabelsTest do
  # The place forms have two sets of location fields: the lowercase parts of
  # the place's link and its postal address. Their labels must tell them apart.
  use RevixWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Revix.{PeopleFixtures, PlacesFixtures}

  setup %{conn: conn} do
    {:ok, owner} = Revix.People.set_person_role(person_fixture(), :owner)
    %{conn: log_in_person(conn, owner), place: place_fixture()}
  end

  test "new and edit place forms label every field distinctly", %{conn: conn, place: place} do
    for path <- [~p"/places/new", ~p"/places/#{place.id}/edit"] do
      {:ok, _lv, html} = live(conn, path)
      doc = LazyHTML.from_document(html)

      labels =
        for label <- LazyHTML.query(doc, "form label"),
            span = label |> LazyHTML.query("span") |> Enum.at(0),
            span != nil,
            do: span |> LazyHTML.text() |> String.trim()

      assert labels -- Enum.uniq(labels) == [], "#{path}: #{inspect(labels)}"

      for {field, label} <- [
            {"country", "URL country code"},
            {"city", "URL city"},
            {"secondary", "URL region"}
          ] do
        input = LazyHTML.query(doc, ~s(input[name="place[#{field}]"]))
        assert LazyHTML.attribute(input, "aria-describedby") == ["place-url-help"], path
        assert label in labels, "#{path}: #{label}"
      end

      assert doc |> LazyHTML.query("#place-url-help") |> LazyHTML.text() =~
               "Lowercase, used in the place's link"
    end
  end
end
