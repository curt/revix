defmodule RevixWeb.ApiV1.FallbackController do
  @moduledoc "Turns app API `{:error, reason}` results into a status and `ErrorJSON` body."
  use RevixWeb, :controller

  alias RevixWeb.ApiV1.ErrorJSON

  def call(conn, {:error, reason}) do
    conn
    |> put_status(status(reason))
    |> json(ErrorJSON.error(reason))
  end

  defp status(:not_found), do: :not_found
  defp status(:forbidden), do: :forbidden
  defp status(:not_draft), do: :conflict
  defp status(_invalid), do: :unprocessable_entity
end
