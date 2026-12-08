defmodule Revix.Ecto.WaypointKindTest do
  use ExUnit.Case, async: true

  alias Revix.Ecto.WaypointKind

  @kinds [start: "start", stop: "stop", end: "end", marked: "marked", gap: "gap"]

  test "type/0 is a string" do
    assert WaypointKind.type() == :string
  end

  test "cast/1 accepts each kind" do
    for {atom, _} <- @kinds, do: assert(WaypointKind.cast(atom) == {:ok, atom})
  end

  test "cast/1 rejects anything else" do
    assert WaypointKind.cast(:pause) == :error
    assert WaypointKind.cast("stop") == :error
  end

  test "load/1 loads each kind" do
    for {atom, string} <- @kinds, do: assert(WaypointKind.load(string) == {:ok, atom})
  end

  test "load/1 rejects anything else" do
    assert WaypointKind.load("pause") == :error
    assert WaypointKind.load(nil) == :error
  end

  test "dump/1 dumps each kind" do
    for {atom, string} <- @kinds, do: assert(WaypointKind.dump(atom) == {:ok, string})
  end

  test "dump/1 rejects anything else" do
    assert WaypointKind.dump(:pause) == :error
    assert WaypointKind.dump("stop") == :error
  end

  test "values/0 lists the kinds" do
    assert WaypointKind.values() == [:start, :stop, :end, :marked, :gap]
  end
end
