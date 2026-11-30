defmodule Revix.Traces.EntryTrace do
  @moduledoc "Links a trace to an entry, in display order."
  use Revix.Schema

  schema "entry_traces" do
    belongs_to :entry, Revix.Entries.Entry
    belongs_to :trace, Revix.Traces.Trace
    field :position, :integer, default: 0

    timestamps()
  end
end
