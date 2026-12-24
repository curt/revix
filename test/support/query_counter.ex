defmodule Revix.QueryCounter do
  @moduledoc """
  Counts the database queries a function makes, in the calling process or in
  tasks it starts, as Ecto does for preloads.
  """

  @doc """
  Queries on the tables in `:except` don't count: a request updates its app
  grant only when the second has changed since the last one.
  """
  def count_queries(fun, opts \\ []) do
    test_pid = self()
    ref = make_ref()
    except = Keyword.get(opts, :except, ["app_grants"])

    :telemetry.attach(
      ref,
      [:revix, :repo, :query],
      fn _event, _measurements, %{source: source}, _config ->
        ours? = test_pid in [self() | Process.get(:"$callers", [])]
        if ours? and source not in except, do: send(test_pid, ref)
      end,
      nil
    )

    fun.()
    :telemetry.detach(ref)
    count_messages(ref, 0)
  end

  defp count_messages(ref, count) do
    receive do
      ^ref -> count_messages(ref, count + 1)
    after
      0 -> count
    end
  end
end
