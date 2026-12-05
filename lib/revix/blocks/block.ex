defmodule Revix.Blocks.Block do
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

  def mark_purged_changeset(block, now),
    do: change(block, purged_at: DateTime.truncate(now, :second))

  defp normalize_value(%{valid?: false} = changeset), do: changeset

  defp normalize_value(changeset) do
    validate_value(get_field(changeset, :kind), changeset)
  end

  defp validate_value(:user, changeset) do
    validate_change(changeset, :value, fn :value, value ->
      user_uri_errors(URI.parse(value))
    end)
  end

  defp validate_value(:domain, changeset) do
    changeset
    |> update_change(:value, &to_host/1)
    |> validate_change(:value, fn :value, host -> host_errors(host) end)
  end

  defp user_uri_errors(%URI{scheme: scheme, host: host})
       when scheme in ["http", "https"] and is_binary(host) and host != "",
       do: []

  defp user_uri_errors(_), do: [value: "must be an http or https URI"]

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
