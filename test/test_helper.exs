ExUnit.start(exclude: [:playwright])
Ecto.Adapters.SQL.Sandbox.mode(Revix.Repo, :manual)

# Browser tests run only with `--only playwright` or `--include playwright`.
if Enum.any?(
     ExUnit.configuration()[:include],
     &(&1 == :playwright or match?({:playwright, _}, &1))
   ) do
  {:ok, _} = PhoenixTest.Playwright.Supervisor.start_link()
  {:ok, {_ip, port}} = RevixWeb.Endpoint.server_info(:http)
  Application.put_env(:phoenix_test, :base_url, "http://localhost:#{port}")

  # The app's absolute URLs (trace files, the CSP socket source) must name the
  # port the browser uses, not the configured 4000.
  endpoint = Application.fetch_env!(:revix, RevixWeb.Endpoint)
  endpoint = Keyword.update(endpoint, :url, [port: port], &Keyword.put(&1, :port, port))
  Application.put_env(:revix, RevixWeb.Endpoint, endpoint)
  RevixWeb.Endpoint.config_change([{RevixWeb.Endpoint, endpoint}], [])
end
