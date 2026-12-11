defmodule RevixWeb.JSTranslationsTest do
  use ExUnit.Case, async: true

  alias RevixWeb.JSTranslations

  @keys ~w(Details Time Until Elevation Position Near Elapsed Distance Start End Stop Waypoint) ++
          [
            "Recording gap",
            "Loading more…",
            "Use two fingers to move the map",
            "Hide password",
            "Show password",
            "Geolocation not supported",
            "Locating...",
            "Located (±%{meters}m)",
            "Error: %{message}",
            "This browser can't share its location.",
            "Location is off for this site. Allow it in your browser and try again.",
            "Couldn't find your location. Try again in a moment.",
            "You have unsaved changes. Leave this page?",
            "Copied",
            "Copy failed"
          ]

  test "keys every script string by its English text" do
    Gettext.put_locale(RevixWeb.Gettext, "en")
    messages = JSTranslations.messages()

    assert Enum.sort(Map.keys(messages)) == Enum.sort(@keys)
    assert Enum.all?(messages, fn {key, text} -> key == text end)
  end

  test "covers every literal the scripts pass to t()" do
    used =
      for path <- Path.wildcard("assets/js/*.js"),
          not String.ends_with?(path, ".test.js"),
          [_, key] <- Regex.scan(~r/\bt\("([^"]+)"/, File.read!(path)),
          uniq: true,
          do: key

    assert used -- @keys == []
  end

  test "translates into the current locale" do
    Gettext.put_locale(RevixWeb.Gettext, "fr")
    assert JSTranslations.messages()["Details"] == "Détails"
  end
end
