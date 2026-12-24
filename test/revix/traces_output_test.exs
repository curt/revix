defmodule Revix.TracesOutputTest do
  @moduledoc """
  Pins what an upload stores, whichever modules read and normalize it. Don't
  regenerate the files: a difference means stored traces would change.
  """
  use Revix.DataCase

  alias Revix.Traces

  import Revix.TracesFixtures

  @fixtures Path.expand("../support/fixtures/traces", __DIR__)

  @walks [
    {"walk_with_stops", ~U[2026-05-08 14:00:00Z], ~U[2026-05-08 17:07:40Z], 2798.616260974232},
    {"walk_with_gap", ~U[2026-05-08 14:00:00Z], ~U[2026-05-08 15:44:16Z], 1758.0073839620072}
  ]

  defp fixture(name), do: Path.join(@fixtures, name)

  defp stored(trace),
    do: [traces_dir(), trace.id, "trace.gpx"] |> Path.join() |> File.read!()

  # Ids are random, so the pinned files have none.
  defp without_ids(doc) do
    doc
    |> String.replace(~r{<revix:id>[^<]+</revix:id>}, "")
    |> String.replace("<extensions></extensions>", "")
  end

  # The last digits of a computed coordinate vary by platform, so round those.
  # Coordinates from the file have at most 7 decimals and are left alone.
  defp rounded(doc) do
    Regex.replace(~r/\d+\.\d{10,}/, doc, fn number ->
      number |> String.to_float() |> Float.round(9) |> Float.to_string()
    end)
  end

  # Waypoint rows hold whole seconds, and reprocessing writes the file from them.
  defp whole_second_waypoints(doc),
    do: Regex.replace(~r/<wpt.*/, doc, &String.replace(&1, ~r/\.\d+Z/, "Z"))

  for {name, starts_at, ends_at, meters} <- @walks do
    test "#{name} is stored as pinned, and again when reprocessed" do
      author = scope_fixture(:contributor)
      expected = rounded(File.read!(fixture(unquote(name) <> ".normalized.gpx")))
      upload = %Plug.Upload{path: fixture(unquote(name) <> ".gpx"), filename: "walk.gpx"}

      {:ok, trace} = Traces.create_trace(author, upload, %{})
      on_exit(fn -> remove_trace_files(trace) end)

      assert trace.starts_at_utc == unquote(Macro.escape(starts_at))
      assert trace.ends_at_utc == unquote(Macro.escape(ends_at))
      assert_in_delta trace.distance_meters, unquote(meters), 1.0e-6

      doc = stored(trace)
      assert length(Regex.scan(~r/<revix:id>/, doc)) == length(trace.waypoints)
      assert doc |> without_ids() |> rounded() == expected

      assert {:ok, reprocessed} = Traces.reprocess_trace(author, trace)
      assert_in_delta reprocessed.distance_meters, unquote(meters), 1.0e-6
      assert stored(reprocessed) == whole_second_waypoints(doc)
    end
  end
end
