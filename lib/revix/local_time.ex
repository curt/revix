defmodule Revix.LocalTime do
  @moduledoc """
  Places a wall-clock time in its IANA zone, including the times a DST change
  makes ambiguous or skips.
  """

  @doc """
  The `DateTime` for `local` in `tz`. A time that happens twice takes the
  earlier instant; a skipped time moves forward by the gap, as browsers do.
  Raises `ArgumentError` for an unknown zone.
  """
  def to_datetime(%NaiveDateTime{} = local, tz) when is_binary(tz) do
    local
    |> DateTime.from_naive(tz)
    |> resolve(local, tz)
  end

  defp resolve({:ok, datetime}, _local, _tz), do: datetime
  defp resolve({:ambiguous, earlier, _later}, _local, _tz), do: earlier

  # Read with the offset in force just before the gap.
  defp resolve({:gap, before, _after}, local, tz) do
    local
    |> NaiveDateTime.add(-(before.utc_offset + before.std_offset), :second)
    |> DateTime.from_naive!("Etc/UTC")
    |> DateTime.shift_zone!(tz)
  end

  defp resolve({:error, reason}, local, tz),
    do: raise(ArgumentError, "can't place #{local} in #{tz}: #{inspect(reason)}")
end
