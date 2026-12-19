defmodule Revix.EmailDomain.InetResolver do
  @moduledoc "Looks up DNS records with OTP's `:inet_res`, waiting at most two seconds."

  @behaviour Revix.EmailDomain.Resolver

  @timeout 2_000

  @impl true
  def resolve(domain, type) do
    case :inet_res.resolve(String.to_charlist(domain), :in, type, timeout: @timeout) do
      {:ok, message} -> {:ok, answers(message, type)}
      {:error, {reason, _message}} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  # Answers can include CNAME records on the way to the ones asked for.
  defp answers(message, type) do
    for record <- :inet_dns.msg(message, :anlist),
        :inet_dns.rr(record, :type) == type,
        do: :inet_dns.rr(record, :data)
  end
end
