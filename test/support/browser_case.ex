defmodule RevixWeb.BrowserCase do
  @moduledoc """
  Case template for tests that drive a real browser through
  `PhoenixTest.Playwright`. Tagged `:playwright`, so they run only under
  `make browser-tests`. Stubs requests to other sites, and adds sign-in and
  tab, focus and socket helpers.
  """

  use ExUnit.CaseTemplate

  import PhoenixTest

  alias PhoenixTest.Playwright.Config
  alias PlaywrightEx.{BrowserContext, Page, Route}

  using opts do
    quote do
      use PhoenixTest.Playwright.Case, unquote(opts)
      use RevixWeb, :verified_routes

      import RevixWeb.BrowserCase

      @moduletag :playwright

      # After PhoenixTest.Playwright.Case, whose setup adds the conn.
      setup :stub_external_requests
    end
  end

  setup do
    RevixWeb.Locale.put(RevixWeb.Locale.default())
    :ok
  end

  # A transparent pixel.
  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
       )

  @doc """
  Answers every https request, such as a map tile, with a blank image. The
  page's load event waits for its images, so a slow tile server stalls `visit/2`.
  """
  def stub_external_requests(%{conn: conn}) do
    PhoenixTest.unwrap(conn, fn %{context_id: context_id} ->
      # A page that moves on mid-request fails the reply; by default that would
      # kill the test.
      opts = [timeout: timeout(), on_error: :message]
      {:ok, _} = BrowserContext.route(context_id, "https://**/*", &blank_image/2, opts)
    end)

    :ok
  end

  defp blank_image(route, _request),
    do: Route.fulfill(route, content_type: "image/png", body: @png)

  defp timeout, do: Config.global(:timeout)

  @doc "Signs `person` in through the magic-link confirm page."
  def sign_in(conn, person) do
    {token, _hashed} = Revix.PeopleFixtures.generate_person_magic_link_token(person)

    conn
    |> visit("/people/signin/#{token}")
    |> click_button("Log me in only this time")
    # Wait for the session cookie, or the next visit can load signed out.
    |> assert_path("/")
  end

  @doc "Waits for the page's LiveView socket to join."
  def assert_live_connected(conn), do: assert_has(conn, ".phx-connected")

  @doc """
  Switches to a new tab, so the page is hidden and loses focus, then back.
  """
  def switch_tab_and_back(conn) do
    PhoenixTest.unwrap(conn, fn %{context_id: context_id, page_id: page_id} ->
      {:ok, other} = BrowserContext.new_page(context_id, timeout: timeout())
      {:ok, _} = Page.bring_to_front(other.guid, timeout: timeout())
      {:ok, _} = Page.bring_to_front(page_id, timeout: timeout())
      Page.close(other.guid, timeout: timeout())
    end)
  end

  @doc """
  Fires the blur and visibility events of a backgrounded, then restored tab,
  which headless browsers don't fire on tab switches. Not `pageshow`: on a
  back-forward cache restore LiveView reloads the page.
  """
  def hide_and_show(conn) do
    PhoenixTest.Playwright.evaluate(conn, """
    (() => {
      const set = (state) => {
        Object.defineProperty(document, "visibilityState", {value: state, configurable: true})
        Object.defineProperty(document, "hidden", {value: state === "hidden", configurable: true})
        document.dispatchEvent(new Event("visibilitychange"))
      }
      window.dispatchEvent(new Event("blur"))
      set("hidden")
      set("visible")
      window.dispatchEvent(new Event("focus"))
      delete document.visibilityState
      delete document.hidden
    })()
    """)
  end

  @doc """
  Drops the LiveView socket, as a suspended tab or lost network does, and
  reconnects it. LiveView rejoins and recovers forms.
  """
  def drop_and_restore_socket(conn) do
    conn
    |> PhoenixTest.Playwright.evaluate("liveSocket.disconnect()")
    |> refute_has(".phx-connected")
    |> PhoenixTest.Playwright.evaluate("liveSocket.connect()")
    |> assert_live_connected()
  end
end
