defmodule Revix.EmailDomain.TestResolver do
  @moduledoc """
  DNS stand-in for `Revix.EmailDomain` in tests: a few named domains return
  edge cases, and every other domain has an MX record, without touching the
  network.
  """

  @behaviour Revix.EmailDomain.Resolver

  @impl true
  def resolve(domain, type) do
    send(self(), {:email_domain_lookup, domain, type})
    answer(domain, type)
  end

  defp answer("nxdomain.test", _type), do: {:error, :nxdomain}
  defp answer("timeout.test", _type), do: {:error, :timeout}
  defp answer("null-mx.test", :mx), do: {:ok, [{0, ~c""}]}
  defp answer("null-mx-dot.test", :mx), do: {:ok, [{0, ~c"."}]}
  defp answer("a-nxdomain.test", :a), do: {:error, :nxdomain}
  defp answer("a-timeout.test", :a), do: {:error, :timeout}
  defp answer("a-only.test", :a), do: {:ok, [{192, 0, 2, 1}]}
  defp answer("aaaa-only.test", :aaaa), do: {:ok, [{0x2001, 0xDB8, 0, 0, 0, 0, 0, 1}]}
  defp answer("mx-timeout.test", :mx), do: {:error, :timeout}

  defp answer(domain, _type)
       when domain in [
              "no-mx.test",
              "a-only.test",
              "aaaa-only.test",
              "mx-timeout.test",
              "a-nxdomain.test",
              "a-timeout.test"
            ],
       do: {:ok, []}

  defp answer(_domain, :mx), do: {:ok, [{10, ~c"mx.example.com"}]}
  defp answer(_domain, _type), do: {:ok, [{192, 0, 2, 1}]}
end
