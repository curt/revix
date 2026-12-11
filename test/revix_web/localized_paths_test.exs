defmodule RevixWeb.LocalizedPathsTest do
  use ExUnit.Case, async: true

  alias RevixWeb.CanonicalRoutes
  alias RevixWeb.Locale
  alias RevixWeb.LocalizedPaths

  @place %{id: "pl", slug: "cafe", country: "us", secondary: nil, city: "boise"}

  @calls [
    {:place_path, [@place]},
    {:place_path, ["pl", "cafe"]},
    {:place_path, ["pl", "us", nil, "boise", "cafe"]},
    {:checkin_path, [%{id: "ck", place: @place}]},
    {:checkin_path, ["ck", "lunch"]},
    {:checkin_path, ["ck", "us", nil, "boise", "cafe"]},
    {:post_path, [%{id: "po", published_at_local: ~N[2026-12-09 10:00:00], name: "Hi"}]},
    {:person_path, [%{id: "pe", username: "ada"}]},
    {:person_path, ["pe", nil]},
    {:tag_path, [%{id: "tg", slug: "hikes"}]},
    {:note_path, ["nt"]}
  ]

  for {fun, args} <- @calls do
    test "#{fun}/#{length(args)} matches CanonicalRoutes in the default locale and is prefixed in others (#{inspect(args)})" do
      canonical = apply(CanonicalRoutes, unquote(fun), unquote(Macro.escape(args)))

      Locale.put("en")
      assert apply(LocalizedPaths, unquote(fun), unquote(Macro.escape(args))) == canonical

      Locale.put("fr")

      assert apply(LocalizedPaths, unquote(fun), unquote(Macro.escape(args))) ==
               "/fr" <> canonical
    end
  end

  test "paths/0 lists every wrapped builder, which the web modules import in CanonicalRoutes' place" do
    assert Enum.sort(LocalizedPaths.paths()) ==
             @calls |> Enum.map(fn {fun, args} -> {fun, length(args)} end) |> Enum.sort()
  end

  describe "localized_url/1" do
    test "prefixes this site's URLs in other locales" do
      url = CanonicalRoutes.absolute_url("/places/pl/cafe")

      Locale.put("fr")

      assert LocalizedPaths.localized_url(url) ==
               CanonicalRoutes.absolute_url("/fr/places/pl/cafe")

      Locale.put("en")
      assert LocalizedPaths.localized_url(url) == url
    end

    test "prefixes the site's root URL" do
      Locale.put("fr")

      assert LocalizedPaths.localized_url(CanonicalRoutes.absolute_url("")) ==
               CanonicalRoutes.absolute_url("/fr")
    end

    test "leaves other sites' URLs and missing ones alone" do
      Locale.put("fr")

      assert LocalizedPaths.localized_url("https://elsewhere.example/@ada") ==
               "https://elsewhere.example/@ada"

      assert LocalizedPaths.localized_url(CanonicalRoutes.absolute_url("") <> "x.example/a") ==
               CanonicalRoutes.absolute_url("") <> "x.example/a"

      assert LocalizedPaths.localized_url(nil) == nil
    end
  end
end
