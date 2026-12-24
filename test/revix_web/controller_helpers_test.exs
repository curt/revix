defmodule RevixWeb.Controller.HelpersTest do
  use ExUnit.Case, async: true

  alias RevixWeb.Controller.Helpers

  setup do: RevixWeb.Locale.put("en")

  test "page_title/2 is the site's alone for a page without a name" do
    assert Helpers.page_title(nil, "My Site") == "My Site"
  end

  test "page_title/2 names the page, then the site" do
    assert Helpers.page_title("Places", "My Site") == "Places · My Site"
  end
end
