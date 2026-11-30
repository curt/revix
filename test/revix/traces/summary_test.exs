defmodule Revix.Traces.SummaryTest do
  use ExUnit.Case, async: true

  alias Revix.Traces.Gpx
  alias Revix.Traces.Gpx.{Segment, Track, Trackpoint}
  alias Revix.Traces.Summary

  defp point(lat, seconds),
    do: %Trackpoint{lat: lat, lon: -105.0, time: DateTime.add(~U[2026-05-08 14:00:00Z], seconds)}

  defp leg(from, to), do: Haversine.distance({-105.0, from}, {-105.0, to})

  test "the earliest and latest times and the distance along each segment" do
    gpx = %Gpx{
      tracks: [
        %Track{
          segments: [
            %Segment{trackpoints: [point(40.0, 10), point(40.01, 1000), point(40.03, 30)]}
          ]
        },
        %Track{
          segments: [
            %Segment{trackpoints: []},
            %Segment{trackpoints: [point(41.0, 5), point(41.02, 900)]}
          ]
        }
      ]
    }

    summary = Summary.summarize(gpx)

    assert summary.starts_at == ~U[2026-05-08 14:00:05Z]
    assert summary.ends_at == ~U[2026-05-08 14:16:40Z]
    # The jump between segments is not travelled distance.
    assert_in_delta summary.distance_meters,
                    leg(40.0, 40.01) + leg(40.01, 40.03) + leg(41.0, 41.02),
                    1.0e-6
  end

  test "compares times chronologically, across a month boundary" do
    early = %Trackpoint{lat: 40.0, lon: -105.0, time: ~U[2026-04-30 23:00:00Z]}
    late = %Trackpoint{lat: 40.0, lon: -105.0, time: ~U[2026-05-01 01:00:00Z]}

    summary =
      Summary.summarize(%Gpx{
        tracks: [%Track{segments: [%Segment{trackpoints: [late, early, late]}]}]
      })

    assert {summary.starts_at, summary.ends_at} == {early.time, late.time}
  end

  test "a single point has no distance" do
    summary =
      Summary.summarize(%Gpx{
        tracks: [%Track{segments: [%Segment{trackpoints: [point(40.0, 0)]}]}]
      })

    assert %Summary{starts_at: t, ends_at: t, distance_meters: +0.0} = summary
    assert t == ~U[2026-05-08 14:00:00Z]
  end

  test "an empty trace has no times" do
    assert %Summary{starts_at: nil, ends_at: nil, distance_meters: +0.0} =
             Summary.summarize(%Gpx{})
  end
end
