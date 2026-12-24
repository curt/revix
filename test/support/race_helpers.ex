defmodule Revix.RaceHelpers do
  @moduledoc """
  Runs real database connections against each other, outside the sandbox.
  Tests using it are `async: false` and delete what they insert.
  """

  import Ecto.Query
  import ExUnit.Assertions

  alias Ecto.Adapters.SQL.Sandbox
  alias Revix.Repo

  @doc """
  Runs `callback` on its own connection while another one holds `record`
  changed by `fields`, committing only once `callback` waits for it. The
  context holds the `:supervisor` of both connections.
  """
  def while_changing(%{supervisor: supervisor}, %schema{id: id}, fields, callback) do
    parent = self()

    change =
      on_connection(supervisor, fn ->
        Repo.transaction(fn ->
          Repo.update_all(from(r in schema, where: r.id == ^id), set: fields)
          send(parent, {:changed, backend_pid()})

          receive do
            :commit -> :ok
          after
            5_000 -> raise "test never released the change"
          end
        end)
      end)

    assert_receive {:changed, change_backend}, 2_000

    waiting =
      on_connection(supervisor, fn ->
        send(parent, {:waiting, backend_pid()})
        callback.()
      end)

    assert_receive {:waiting, waiting_backend}, 2_000
    deadline = System.monotonic_time(:millisecond) + 2_000
    unboxed(fn -> await_blocked(waiting_backend, change_backend, deadline) end)

    send(change.pid, :commit)
    assert {:ok, :ok} = Task.await(change)
    Task.await(waiting)
  end

  @doc """
  Runs `callback` `count` times at once, each on its own connection, and
  returns the results. All wait for their connections before any starts.
  """
  def at_once(%{supervisor: supervisor}, count, callback) do
    parent = self()

    tasks =
      for _ <- 1..count do
        on_connection(supervisor, fn ->
          send(parent, {:ready, self()})

          receive do
            :go -> callback.()
          after
            5_000 -> raise "test never started the race"
          end
        end)
      end

    for %{pid: pid} <- tasks, do: assert_receive({:ready, ^pid}, 2_000)
    for %{pid: pid} <- tasks, do: send(pid, :go)
    Task.await_many(tasks)
  end

  defp await_blocked(waiting, blocker, deadline) do
    %{rows: [[blockers]]} = Repo.query!("SELECT pg_blocking_pids($1)", [waiting])

    unless blocker in blockers do
      assert System.monotonic_time(:millisecond) < deadline, "never waited for the change"
      await_blocked(waiting, blocker, deadline)
    end
  end

  defp backend_pid do
    %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
    pid
  end

  def reload(%schema{id: id}), do: unboxed(fn -> Repo.get!(schema, id) end)
  def unboxed(callback), do: Sandbox.unboxed_run(Repo, callback)

  defp on_connection(supervisor, callback),
    do: Task.Supervisor.async_nolink(supervisor, fn -> unboxed(callback) end)
end
