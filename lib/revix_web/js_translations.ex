defmodule RevixWeb.JSTranslations do
  @moduledoc """
  Owns the catalog of interface text the scripts show, keyed by its English
  text and rendered into `<body data-i18n>` for `assets/js/i18n.js`.
  """

  use Gettext, backend: RevixWeb.Gettext

  def messages do
    %{
      "Details" => gettext("Details"),
      "Time" => gettext("Time"),
      "Until" => gettext("Until"),
      "Elevation" => gettext("Elevation"),
      "Position" => gettext("Position"),
      "Near" => gettext("Near"),
      "Elapsed" => gettext("Elapsed"),
      "Distance" => gettext("Distance"),
      "Start" => gettext("Start"),
      "End" => gettext("End"),
      "Stop" => gettext("Stop"),
      "Waypoint" => gettext("Waypoint"),
      "Recording gap" => gettext("Recording gap"),
      "Loading more…" => gettext("Loading more…"),
      "Use two fingers to move the map" => gettext("Use two fingers to move the map"),
      "Hide password" => gettext("Hide password"),
      "Show password" => gettext("Show password"),
      "Geolocation not supported" => gettext("Geolocation not supported"),
      "Locating..." => gettext("Locating..."),
      # Each binding is bound to itself, so it stays for i18n.js to fill.
      "Located (±%{meters}m)" => gettext("Located (±%{meters}m)", meters: "%{meters}"),
      "Error: %{message}" => gettext("Error: %{message}", message: "%{message}"),
      "This browser can't share its location." =>
        gettext("This browser can't share its location."),
      "Location is off for this site. Allow it in your browser and try again." =>
        gettext("Location is off for this site. Allow it in your browser and try again."),
      "Couldn't find your location. Try again in a moment." =>
        gettext("Couldn't find your location. Try again in a moment."),
      "Copied" => gettext("Copied"),
      "Copy failed" => gettext("Copy failed"),
      "You have unsaved changes. Leave this page?" =>
        gettext("You have unsaved changes. Leave this page?")
    }
  end
end
