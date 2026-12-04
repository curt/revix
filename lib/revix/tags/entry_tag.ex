defmodule Revix.Tags.EntryTag do
  @moduledoc "Links a tag to an entry."
  use Revix.Schema

  schema "entry_tags" do
    belongs_to :entry, Revix.Entries.Entry
    belongs_to :tag, Revix.Tags.Tag

    timestamps()
  end
end
