defmodule Revix.Blocks.Block do
  @moduledoc """
  One block on a remote actor or domain, and the URI and host normalization
  that matching depends on.
  """

  use Revix.Schema
  import Ecto.Changeset

  schema "blocks" do
    field :kind, Revix.Ecto.BlockKind
    field :value, :string
    field :purged_at, :utc_datetime

    timestamps()
  end

  def changeset(block, attrs) do
    block
    |> cast(attrs, [:kind, :value])
    |> update_change(:value, &String.trim/1)
    |> validate_required([:kind, :value])
    |> normalize_value()
    |> unique_constraint(:value, name: :blocks_kind_value_index, message: "is already blocked")
  end

  @doc """
  An actor URI in the form blocks compare: lowercased scheme and host, no
  trailing dot on the host, and no fragment (a pasted key id like `#main-key`).
  The path is left alone, since it is case-sensitive. Anything that isn't an
  http(s) URI with a host is returned unchanged.
  """
  def normalize_uri(uri) when is_binary(uri), do: normalize_parsed(URI.parse(uri), uri)
  def normalize_uri(uri), do: uri

  @doc "A host lowercased and without a trailing dot, or nil."
  def normalize_host(host) when is_binary(host) and host != "",
    do: host |> String.trim_trailing(".") |> String.downcase()

  def normalize_host(_host), do: nil

  defp normalize_parsed(%URI{scheme: scheme, host: host} = parsed, uri)
       when is_binary(scheme) and is_binary(host) and host != "",
       do: normalize_http(String.downcase(scheme), parsed, uri)

  defp normalize_parsed(_parsed, uri), do: uri

  defp normalize_http(scheme, parsed, _uri) when scheme in ["http", "https"],
    do:
      URI.to_string(%{parsed | scheme: scheme, host: normalize_host(parsed.host), fragment: nil})

  defp normalize_http(_scheme, _parsed, uri), do: uri

  def mark_purged_changeset(block, now),
    do: change(block, purged_at: DateTime.truncate(now, :second))

  defp normalize_value(%{valid?: false} = changeset), do: changeset

  defp normalize_value(changeset) do
    validate_value(get_field(changeset, :kind), changeset)
  end

  defp validate_value(:user, changeset) do
    changeset
    |> validate_change(:value, fn :value, value -> user_uri_errors(URI.parse(value)) end)
    |> update_change(:value, &normalize_uri/1)
    |> validate_change(:value, fn :value, value ->
      local_user_errors(normalize_host(URI.parse(value).host) == local_host())
    end)
  end

  defp validate_value(:domain, changeset) do
    changeset
    |> update_change(:value, &to_host/1)
    |> validate_change(:value, fn :value, host -> host_errors(host) end)
    |> validate_change(:value, fn :value, host ->
      local_domain_errors(covers?(host, local_host()))
    end)
  end

  defp local_host, do: normalize_host(Revix.URLs.local_host())

  defp covers?(domain, host), do: host == domain or String.ends_with?(host, "." <> domain)

  defp local_user_errors(true), do: [value: "is a person on this site"]
  defp local_user_errors(false), do: []

  defp local_domain_errors(true), do: [value: "would block this site"]
  defp local_domain_errors(false), do: []

  defp user_uri_errors(%URI{scheme: scheme, host: host})
       when is_binary(scheme) and is_binary(host) and host != "" do
    user_scheme_errors(String.downcase(scheme))
  end

  defp user_uri_errors(_), do: [value: "must be an http or https URI"]

  defp user_scheme_errors(scheme) when scheme in ["http", "https"], do: []
  defp user_scheme_errors(_scheme), do: [value: "must be an http or https URI"]

  # A pasted URL is reduced to its host; a bare host may carry a trailing dot.
  defp to_host(value) do
    value
    |> host_part()
    |> String.trim_trailing(".")
    |> String.downcase()
  end

  defp host_part(value) do
    case URI.parse(value) do
      %URI{host: host} when is_binary(host) and host != "" -> host
      _ -> value
    end
  end

  defp host_errors(host) do
    cond do
      not Regex.match?(
        ~r/\A[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*\z/,
        host
      ) ->
        [value: "must be a domain name"]

      Domainatrex.tld?(host) ->
        [value: "is a public suffix and can't be blocked"]

      true ->
        []
    end
  end
end
