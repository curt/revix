defmodule Revix.ImportCapacityTest do
  use ExUnit.Case, async: true

  alias Revix.ImportCapacity

  test "rejects excess work and recovers when the request process exits" do
    server = start_supervised!({ImportCapacity, name: __MODULE__, limit: 1})
    supervisor = start_supervised!(Task.Supervisor)
    parent = self()

    task =
      Task.Supervisor.async_nolink(supervisor, fn ->
        ImportCapacity.run(
          fn ->
            send(parent, :acquired)

            receive do
              :stop -> :ok
            end
          end,
          server
        )
      end)

    assert_receive :acquired

    assert {:error, :import_busy} =
             ImportCapacity.run(fn -> flunk("ran without a slot") end, server)

    Process.exit(task.pid, :kill)
    assert_receive {:DOWN, ref, :process, _, :killed} when ref == task.ref
    assert :available = await_slot(server, System.monotonic_time(:millisecond) + 1_000)
  end

  defp await_slot(server, deadline) do
    case ImportCapacity.run(fn -> :available end, server) do
      {:error, :import_busy} ->
        assert System.monotonic_time(:millisecond) < deadline
        await_slot(server, deadline)

      available ->
        available
    end
  end
end
