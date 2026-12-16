defmodule Revix.LocalTimeTest do
  use ExUnit.Case, async: true

  alias Revix.LocalTime

  describe "to_datetime/2" do
    test "places an ordinary wall time in its zone" do
      assert LocalTime.to_datetime(~N[2026-07-15 10:30:00], "America/New_York") ==
               DateTime.from_naive!(~N[2026-07-15 10:30:00], "America/New_York")
    end

    test "takes the earlier instant of a time that happens twice" do
      dt = LocalTime.to_datetime(~N[2026-11-01 01:30:00], "America/New_York")

      assert DateTime.to_naive(dt) == ~N[2026-11-01 01:30:00]
      assert dt.zone_abbr == "EDT"
      assert DateTime.shift_zone!(dt, "Etc/UTC") == ~U[2026-11-01 05:30:00Z]
    end

    test "moves a skipped time forward by the gap" do
      dt = LocalTime.to_datetime(~N[2026-03-08 02:30:00], "America/New_York")

      assert DateTime.to_naive(dt) == ~N[2026-03-08 03:30:00]
      assert dt.zone_abbr == "EDT"
      assert DateTime.shift_zone!(dt, "Etc/UTC") == ~U[2026-03-08 07:30:00Z]
    end

    test "counts summer time when moving past a gap" do
      # London's 1941 double summer time: 2:00 BST jumped to 3:00 BDST.
      dt = LocalTime.to_datetime(~N[1941-05-04 02:30:00], "Europe/London")

      assert DateTime.to_naive(dt) == ~N[1941-05-04 03:30:00]
      assert dt.zone_abbr == "BDST"
    end

    test "raises for an unknown zone" do
      assert_raise ArgumentError, fn ->
        LocalTime.to_datetime(~N[2026-07-15 10:30:00], "Mars/Olympus")
      end
    end
  end
end
