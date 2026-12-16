defmodule Revix.Workers.FetchRemoteAvatarWorker do
  @moduledoc """
  Downloads a remote person's avatar outside the request that found it.
  """

  use Oban.Worker, queue: :federation, max_attempts: 1

  alias Revix.Federation.Actors
  alias Revix.People.Person
  alias Revix.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"person_id" => id, "icon_url" => icon_url}}) do
    Person
    |> Repo.get(id)
    |> store(icon_url)
  end

  defp store(nil, _icon_url), do: {:discard, :not_found}

  defp store(%Person{} = person, icon_url) do
    case Actors.store_remote_avatar(person, icon_url) do
      :ok -> :ok
      {:error, reason} -> {:discard, reason}
    end
  end
end
