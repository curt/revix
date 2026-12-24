defmodule RevixWeb.ApiSchemas.Fields do
  @moduledoc "Field schemas several `RevixWeb.ApiSchemas` share."

  alias OpenApiSpex.Schema

  @nullable_string %Schema{type: :string, nullable: true}
  # Not `date-time`: that format needs an offset.
  @local_time %Schema{
    type: :string,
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

  @current_tz %Schema{
    type: :string,
    description: "The device's IANA time zone; the time itself is the server's",
    example: "Europe/Paris"
  }
  @liked %Schema{type: :boolean, description: "Whether you like it"}
  @next_cursor %Schema{
    type: :string,
    nullable: true,
    description: "Pass as `cursor` for the next page; null at the end"
  }

  def nullable_string, do: @nullable_string
  def local_time, do: @local_time
  def nullable_local_time, do: %{@local_time | nullable: true}
  def utc_time, do: @utc_time
  def visibility, do: @visibility
  def current_tz, do: @current_tz
  def liked, do: @liked
  def next_cursor, do: @next_cursor

  @doc "A function, not an attribute: it names a schema that uses this module."
  def author do
    %Schema{
      allOf: [RevixWeb.ApiSchemas.Person],
      nullable: true,
      description: "Null when their profile isn't on this server"
    }
  end
end
