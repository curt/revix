defmodule RevixWeb.ApiSchemas.Fields do
  @moduledoc "Field schemas several `RevixWeb.ApiSchemas` share."

  alias OpenApiSpex.Schema

  @nullable_string %Schema{type: :string, nullable: true}
  # Not `date-time`: that format needs an offset.
  @local_time %Schema{
    type: :string,
    nullable: true,
    pattern: ~S"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2})?$",
    description: "Wall-clock time in the matching `_tz` zone, without an offset",
    example: "2026-12-15T09:30:00"
  }
  @utc_time %Schema{type: :string, format: :"date-time", nullable: true}
  @visibility %Schema{
    type: :string,
    enum: ["public", "instance", "followers", "private"],
    description: "Who may see the entry. Published entries keep theirs."
  }

  def nullable_string, do: @nullable_string
  def local_time, do: @local_time
  def utc_time, do: @utc_time
  def visibility, do: @visibility
end
