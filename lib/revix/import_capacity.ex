defmodule Revix.ImportCapacity do
  @moduledoc "Bounds in-flight import writes on this application node."

  use GenServer

  def start_link(opts) do
    GenServer.start_link(__MODULE__, Keyword.get(opts, :limit, 2),
      name: Keyword.get(opts, :name, __MODULE__)
    )
  end

  def run(callback, server \\ __MODULE__) do
    case GenServer.call(server, :acquire) do
      {:ok, ref} ->
        try do
          callback.()
        after
          GenServer.cast(server, {:release, ref})
        end

      :busy ->
        {:error, :import_busy}
    end
  end

  @impl true
  def init(limit), do: {:ok, %{limit: limit, active: MapSet.new()}}

  @impl true
  def handle_call(:acquire, {pid, _tag}, state) do
    if MapSet.size(state.active) < state.limit do
      ref = Process.monitor(pid)
      {:reply, {:ok, ref}, %{state | active: MapSet.put(state.active, ref)}}
    else
      {:reply, :busy, state}
    end
  end

  @impl true
  def handle_cast({:release, ref}, state) do
    Process.demonitor(ref, [:flush])
    {:noreply, drop(state, ref)}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state), do: {:noreply, drop(state, ref)}

  defp drop(state, ref), do: %{state | active: MapSet.delete(state.active, ref)}
end
