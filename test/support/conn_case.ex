defmodule RevixWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use RevixWeb.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint RevixWeb.Endpoint

      use RevixWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import RevixWeb.ConnCase

      use Oban.Testing, repo: Revix.Repo
    end
  end

  setup tags do
    Revix.DataCase.setup_sandbox(tags)

    # Components rendered outside a request still need the locale PutLocale sets.
    RevixWeb.Locale.put(RevixWeb.Locale.default())

    # A distinct loopback address per test keeps per-IP rate limits from
    # carrying over between tests that all sign in.
    remote_ip = {127, :rand.uniform(254), :rand.uniform(254), :rand.uniform(254)}
    {:ok, conn: %{Phoenix.ConnTest.build_conn() | remote_ip: remote_ip}}
  end

  @doc """
  Setup helper that registers and logs in people.

      setup :register_and_log_in_person

  It stores an updated connection and a registered person in the
  test context.
  """
  def register_and_log_in_person(%{conn: conn} = context) do
    person = Revix.PeopleFixtures.person_fixture()
    scope = Revix.People.Scope.for_person(person)

    opts =
      context
      |> Map.take([:token_authenticated_at])
      |> Enum.into([])

    %{conn: log_in_person(conn, person, opts), person: person, scope: scope}
  end

  @doc """
  Setup helper that signs a new person in to the app API with an OAuth
  access token for the `:app_scope` tag's scopes (default `"read write"`).
  """
  def sign_in_app(%{conn: conn} = context) do
    scope = Revix.People.Scope.for_person(Revix.PeopleFixtures.person_fixture())
    %{conn: app_conn(conn, scope, Map.get(context, :app_scope, "read write")), scope: scope}
  end

  @doc "Puts an app access token for `scope` with `scopes` on `conn`."
  def app_conn(conn, scope, scopes \\ "read write") do
    %{access_token: token} = Revix.AppAuthFixtures.grant_fixture(scope, %{"scope" => scopes})

    conn
    |> Plug.Conn.put_req_header("accept", "application/json")
    |> Plug.Conn.put_req_header("authorization", "Bearer " <> token)
  end

  @doc """
  Logs the given `person` into the `conn`.

  It returns an updated `conn`.
  """
  def log_in_person(conn, person, opts \\ []) do
    token = Revix.People.generate_person_session_token(person)

    maybe_set_token_authenticated_at(token, opts[:token_authenticated_at])

    conn
    |> Phoenix.ConnTest.init_test_session(%{})
    |> Plug.Conn.put_session(:person_token, token)
  end

  defp maybe_set_token_authenticated_at(_token, nil), do: nil

  defp maybe_set_token_authenticated_at(token, authenticated_at) do
    Revix.PeopleFixtures.override_token_authenticated_at(token, authenticated_at)
  end

  @doc """
  Waits for the place-search result to be delivered to the LiveView,
  indicated by the loading spinner disappearing from the rendered output.

  Retries up to 100 times with 20 ms between attempts. Use this instead of
  `Process.sleep` after triggering a "locate" event in LiveView tests.
  """
  def wait_for_place_search(view) do
    Enum.reduce_while(1..100, nil, fn _, _ ->
      html = Phoenix.LiveViewTest.render(view)

      if html =~ "loading-spinner" do
        wait_briefly()
        {:cont, html}
      else
        {:halt, html}
      end
    end)
  end

  @doc """
  Waits for the OSM nearby-search result to arrive in PlaceEditLive.
  Polls until the "Searching for nearby places" spinner disappears. If the search
  finishes before the first poll, returns the current HTML immediately.
  """
  def wait_for_osm_search(view) do
    Enum.reduce_while(1..100, Phoenix.LiveViewTest.render(view), fn _, _acc ->
      html = Phoenix.LiveViewTest.render(view)

      if html =~ "Searching for nearby places" do
        wait_briefly()
        {:cont, html}
      else
        {:halt, html}
      end
    end)
  end

  @doc """
  Waits for the OSM sync result to arrive in PlaceEditLive,
  indicated by the osm_sync_loading spinner disappearing.
  """
  def wait_for_osm_sync(view) do
    Enum.reduce_while(1..100, nil, fn _, _ ->
      html = Phoenix.LiveViewTest.render(view)

      if html =~ "loading-spinner loading-xs" do
        wait_briefly()
        {:cont, html}
      else
        {:halt, html}
      end
    end)
  end

  @doc """
  Stubs Overpass so an element fetch returns `element` and the boundary
  lookup that follows returns relations with the given `boundary_tags`.
  """
  def stub_overpass_element(element, boundary_tags \\ []) do
    Req.Test.stub(:overpass, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      Req.Test.json(conn, %{"elements" => overpass_elements(raw, element, boundary_tags)})
    end)
  end

  defp overpass_elements(raw, element, boundary_tags) do
    if URI.decode_query(raw)["data"] =~ "is_in(" do
      Enum.map(boundary_tags, &%{"type" => "relation", "id" => 1, "tags" => &1})
    else
      [element]
    end
  end

  @us_boundaries [
    %{"boundary" => "administrative", "admin_level" => "2", "ISO3166-1:alpha2" => "US"},
    %{"boundary" => "administrative", "admin_level" => "4", "ISO3166-2" => "US-CO"},
    %{"boundary" => "administrative", "admin_level" => "8", "name" => "Boulder"}
  ]

  @doc "Boundary tags for a point in Boulder, Colorado."
  def us_boundaries, do: @us_boundaries

  @doc """
  Polls a LiveView until `text` appears in rendered HTML.
  """
  def wait_for_text(view, text, attempts \\ 100) do
    Enum.reduce_while(1..attempts, Phoenix.LiveViewTest.render(view), fn _, _ ->
      html = Phoenix.LiveViewTest.render(view)

      if html =~ text do
        {:halt, html}
      else
        wait_briefly()
        {:cont, html}
      end
    end)
  end

  @doc """
  Polls a LiveView until `text` is no longer present in rendered HTML.
  """
  def wait_until_text_absent(view, text, attempts \\ 100) do
    Enum.reduce_while(1..attempts, Phoenix.LiveViewTest.render(view), fn _, _ ->
      html = Phoenix.LiveViewTest.render(view)

      if html =~ text do
        wait_briefly()
        {:cont, html}
      else
        {:halt, html}
      end
    end)
  end

  defp wait_briefly do
    receive do
    after
      20 -> :ok
    end
  end
end
