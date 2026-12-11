defmodule RevixWeb.Plugs.PutLocaleTest do
  use ExUnit.Case, async: true

  import Plug.Test

  alias RevixWeb.Locale
  alias RevixWeb.Plugs.PutLocale

  defp run(conn), do: PutLocale.call(conn, PutLocale.init([]))

  test "makes the path's locale current and assigns it" do
    conn = conn(:get, "/fr/posts/abc") |> run()

    assert conn.assigns.locale == "fr"
    assert conn.assigns.current_path == "/fr/posts/abc"
    assert Locale.current() == "fr"
    assert Process.get(:rtx_branch) == 1
  end

  test "keeps the query in the current path" do
    assert (conn(:get, "/fr/posts?page=2") |> run()).assigns.current_path == "/fr/posts?page=2"
  end

  test "uses the default locale on unprefixed paths" do
    Locale.put("fr")
    conn = conn(:get, "/posts/abc") |> run()

    assert conn.assigns.locale == "en"
    assert Locale.current() == "en"
    assert Process.get(:rtx_branch) == 0
  end
end
