defmodule Revix.Tags.TraceTag do
  @moduledoc "Links a tag to a trace."
  use Revix.Schema

  schema "trace_tags" do
    belongs_to :trace, Revix.Traces.Trace
    belongs_to :tag, Revix.Tags.Tag

    timestamps()
  end
end
