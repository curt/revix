defmodule Revix.EntryRevisions.EntryRevision do
  @moduledoc "One numbered snapshot of a published local entry."
  use Revix.Schema

  schema "entry_revisions" do
    belongs_to :entry, Revix.Entries.Entry
    field :number, :integer
    field :snapshot, :map

    timestamps(updated_at: false)
  end
end
