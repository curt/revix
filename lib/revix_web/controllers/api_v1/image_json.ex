defmodule RevixWeb.ApiV1.ImageJSON do
  @moduledoc "App API bodies for images."

  alias Revix.Uploaders.Image

  def show(%{image: image}), do: data(image)

  def data(image) do
    %{
      id: image.id,
      url: Image.public_url(image, :large),
      thumb_url: Image.public_url(image, :thumb),
      alt: image.alt,
      caption: image.caption
    }
  end
end
