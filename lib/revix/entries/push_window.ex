defmodule Revix.Entries.PushWindow do
  @moduledoc """
  Whether changes to a published entry are still pushed out (federated Updates,
  companion-tag notifications). Past `update_push_max_age_days` under
  `config :revix, :federation`, edits stay local and other servers pull them.
  """

  alias Revix.Entries.Entry

  @doc """
  True for drafts and for entries published at most `:max_age_days` before
  `:now`. Both options default to the configured window and the current time.
  """
  def open?(%Entry{published_at_utc: published}, opts \\ []), do: within?(published, opts)

  defp within?(nil, _opts), do: true

  defp within?(%DateTime{} = published, opts) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    max_age_days = Keyword.get_lazy(opts, :max_age_days, &max_age_days/0)
    DateTime.diff(now, published, :second) <= max_age_days * 86_400
  end

  defp max_age_days,
    do: Application.fetch_env!(:revix, :federation)[:update_push_max_age_days]
end
