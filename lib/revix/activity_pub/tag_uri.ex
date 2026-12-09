defmodule Revix.ActivityPub.TagUri do
  @moduledoc """
  Generates `tag:` URIs for activities that have no URL of their own, such as a
  follow or like whose sender gave no `id`.
  """

  def generate(type) do
    id = Revix.Ecto.Base58Id.autogenerate()
    authority = System.get_env("REVIX_HOST", "revix")
    {id, "tag:#{authority},#{Date.utc_today()}:#{type}:#{id}"}
  end
end
