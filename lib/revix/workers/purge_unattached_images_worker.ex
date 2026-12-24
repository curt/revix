defmodule Revix.Workers.PurgeUnattachedImagesWorker do
  @moduledoc "Hourly purge of uploaded images that no entry took up."
  use Oban.Worker, queue: :federation

  alias Revix.Media

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    hours = Application.get_env(:revix, :purge_unattached_images)[:grace_period_hours] || 24
    {:ok, _count} = Media.purge_unattached_images(hours)
    :ok
  end
end
