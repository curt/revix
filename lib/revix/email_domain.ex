defmodule Revix.EmailDomain do
  @moduledoc """
  Checks whether an email address's domain can receive mail, via DNS.

  A domain takes mail when it has an MX record that isn't a null MX
  (RFC 7505), or no MX but an A or AAAA record (the implicit mail host). A
  domain that doesn't exist takes none. Other lookup failures, such as
  timeouts, count as deliverable, so a DNS hiccup never blocks a real person.
  The resolver is `config :revix, :email_domain_resolver`.
  """

  def deliverable?(email) when is_binary(email) do
    email
    |> domain()
    |> check()
  end

  defp domain(email) do
    case String.split(email, "@") do
      [_no_at] -> ""
      parts -> parts |> List.last() |> String.downcase() |> String.trim_trailing(".")
    end
  end

  # Addresses without a domain are left to the email format validation.
  defp check(""), do: true
  defp check(domain), do: domain |> resolve(:mx) |> mx_result(domain)

  defp mx_result({:ok, [{_priority, exchange}]}, _domain) when exchange in [~c"", ~c"."],
    do: false

  defp mx_result({:ok, [_ | _]}, _domain), do: true
  defp mx_result({:ok, []}, domain), do: address_record?(domain)
  defp mx_result({:error, :nxdomain}, _domain), do: false
  defp mx_result({:error, _reason}, _domain), do: true

  defp address_record?(domain), do: has_records?(domain, :a) or has_records?(domain, :aaaa)

  defp has_records?(domain, type), do: domain |> resolve(type) |> records?()

  defp records?({:ok, records}), do: records != []
  defp records?({:error, :nxdomain}), do: false
  defp records?({:error, _reason}), do: true

  defp resolve(domain, type), do: resolver().resolve(domain, type)

  defp resolver,
    do: Application.get_env(:revix, :email_domain_resolver, Revix.EmailDomain.InetResolver)
end
