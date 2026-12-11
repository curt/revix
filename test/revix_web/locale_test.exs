defmodule RevixWeb.LocaleTest do
  use ExUnit.Case, async: true

  alias RevixWeb.Locale

  test "English is the default and listed first" do
    assert Locale.default() == "en"
    assert Locale.locales() == ["en", "fr"]
  end

  test "names each locale in its own language" do
    assert Locale.name("en") == "English"
    assert Locale.name("fr") == "Français"
  end

  describe "split_path/1" do
    test "separates a known locale prefix from the rest of the path" do
      assert Locale.split_path("/fr/posts/abc") == {"fr", "/posts/abc"}
      assert Locale.split_path("/en/posts/abc") == {"en", "/posts/abc"}
    end

    test "treats a bare locale as that locale's home page" do
      assert Locale.split_path("/fr") == {"fr", "/"}
      assert Locale.split_path("/fr/") == {"fr", "/"}
    end

    test "leaves unprefixed paths and unknown prefixes alone" do
      assert Locale.split_path("/posts/abc") == {nil, "/posts/abc"}
      assert Locale.split_path("/") == {nil, "/"}
      assert Locale.split_path("/french/x") == {nil, "/french/x"}
      assert Locale.split_path("/de/posts") == {nil, "/de/posts"}
    end
  end

  describe "path_locale/1" do
    test "is the prefix's locale, or the default without one" do
      assert Locale.path_locale("/fr/posts") == "fr"
      assert Locale.path_locale("/posts") == "en"
      assert Locale.path_locale("/de/posts") == "en"
    end
  end

  describe "localize_path/2" do
    test "leaves paths in the default locale unprefixed" do
      assert Locale.localize_path("/posts/abc", "en") == "/posts/abc"
    end

    test "prefixes other locales" do
      assert Locale.localize_path("/posts/abc?x=1", "fr") == "/fr/posts/abc?x=1"
      assert Locale.localize_path("/@ada", "fr") == "/fr/@ada"
    end

    test "maps the home page to the bare prefix" do
      assert Locale.localize_path("/", "fr") == "/fr"
      assert Locale.localize_path("/?geo", "fr") == "/fr?geo"
    end

    test "uses the current locale by default" do
      Locale.put("fr")
      assert Locale.localize_path("/posts") == "/fr/posts"
      Locale.put("en")
      assert Locale.localize_path("/posts") == "/posts"
    end
  end

  describe "localize_url/2" do
    test "prefixes an absolute URL's path for other locales" do
      assert Locale.localize_url("https://example.com/posts/abc?x=1", "fr") ==
               "https://example.com/fr/posts/abc?x=1"

      assert Locale.localize_url("https://example.com/", "fr") == "https://example.com/fr"
      assert Locale.localize_url("https://example.com", "fr") == "https://example.com/fr"
    end

    test "leaves URLs in the default locale alone" do
      assert Locale.localize_url("https://example.com/posts", "en") == "https://example.com/posts"
      assert Locale.localize_url("https://example.com", "en") == "https://example.com"
    end
  end

  describe "alternates/1" do
    test "lists the path in every locale, from any locale's version" do
      expected = [{"en", "/posts/abc?x=1"}, {"fr", "/fr/posts/abc?x=1"}]
      assert Locale.alternates("/posts/abc?x=1") == expected
      assert Locale.alternates("/fr/posts/abc?x=1") == expected
    end

    test "covers the home page" do
      assert Locale.alternates("/fr") == [{"en", "/"}, {"fr", "/fr"}]
    end
  end

  describe "put/1 and current/0" do
    test "sets the Gettext locale and the route branch" do
      Locale.put("fr")
      assert Locale.current() == "fr"
      assert Gettext.get_locale(RevixWeb.Gettext) == "fr"
      assert Process.get(:rtx_branch) == 1

      Locale.put("en")
      assert Locale.current() == "en"
      assert Process.get(:rtx_branch) == 0
    end
  end

  describe "preferred/1" do
    test "picks the highest-quality supported language" do
      assert Locale.preferred("de-DE, fr-CA;q=0.8, en;q=0.5") == "fr"
      assert Locale.preferred("en;q=0.4, fr;q=0.9") == "fr"
      assert Locale.preferred("en-US,fr;q=0.8") == "en"
    end

    test "is nil when nothing supported is acceptable" do
      assert Locale.preferred("de, es;q=0.5") == nil
      assert Locale.preferred("fr;q=0, de") == nil
      assert Locale.preferred("") == nil
      assert Locale.preferred(nil) == nil
    end
  end
end
