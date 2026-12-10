defmodule RevixWeb.Live.LocaleTest do
  use ExUnit.Case, async: true

  import Plug.Test

  alias Phoenix.LiveView.Socket
  alias RevixWeb.Live.Locale, as: LiveLocale
  alias RevixWeb.Locale

  defp connected_socket, do: %Socket{transport_pid: self()}

  describe "on_mount/4" do
    test "makes the session's locale current and assigns it" do
      Locale.put("en")

      assert {:cont, socket} =
               LiveLocale.on_mount(:default, %{}, %{"locale" => "fr"}, connected_socket())

      assert socket.assigns.locale == "fr"
      assert Locale.current() == "fr"
      assert Process.get(:rtx_branch) == 1
    end

    test "falls back to the default when connected without a known locale" do
      for session <- [%{}, %{"locale" => "de"}] do
        Locale.put("fr")
        assert {:cont, socket} = LiveLocale.on_mount(:default, %{}, session, connected_socket())
        assert socket.assigns.locale == "en"
        assert Locale.current() == "en"
      end
    end

    test "keeps the request's locale on the disconnected render" do
      Locale.put("fr")
      assert {:cont, socket} = LiveLocale.on_mount(:default, %{}, %{}, %Socket{})
      assert socket.assigns.locale == "fr"
      assert Locale.current() == "fr"
    end
  end

  test "assigns the session's current path" do
    session = %{"locale" => "fr", "current_path" => "/fr/@ada"}
    assert {:cont, socket} = LiveLocale.on_mount(:default, %{}, session, connected_socket())
    assert socket.assigns.current_path == "/fr/@ada"
  end

  test "routed LiveViews track the current path as it changes" do
    socket = %Socket{
      transport_pid: self(),
      router: RevixWeb.Router,
      private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}, live_temp: %{}}
    }

    assert {:cont, socket} = LiveLocale.on_mount(:default, %{}, %{"locale" => "fr"}, socket)

    assert {:cont, socket} =
             LiveLocale.handle_params(%{}, "http://localhost/fr/checkins/new?x=1", socket)

    assert socket.assigns.current_path == "/fr/checkins/new?x=1"

    assert {:cont, socket} =
             LiveLocale.handle_params(%{}, "http://localhost/fr/checkins/new", socket)

    assert socket.assigns.current_path == "/fr/checkins/new"
  end

  test "session/1 carries the request's locale and path into the LiveView session" do
    conn =
      conn(:get, "/fr/checkins/new")
      |> Plug.Conn.assign(:locale, "fr")
      |> Plug.Conn.assign(:current_path, "/fr/checkins/new")

    assert LiveLocale.session(conn) == %{"locale" => "fr", "current_path" => "/fr/checkins/new"}
  end
end
