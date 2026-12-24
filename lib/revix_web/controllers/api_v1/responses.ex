defmodule RevixWeb.ApiV1.Responses do
  @moduledoc "Response specs the app API operations share."

  alias RevixWeb.ApiSchemas

  def ok(description, schema), do: {description, "application/json", schema}

  @doc "The token failures every operation may answer with."
  def auth do
    [
      unauthorized: {"Missing, expired or revoked token", "application/json", ApiSchemas.Error},
      forbidden:
        {"Token lacks the scope, or the entry isn't yours", "application/json", ApiSchemas.Error},
      too_many_requests:
        {"Rate limited; try again in a minute", "application/json", ApiSchemas.Error}
    ]
  end

  def unprocessable,
    do: [unprocessable_entity: {"Invalid request", "application/json", ApiSchemas.Error}]

  def not_found, do: [not_found: {"Not found", "application/json", ApiSchemas.Error}]

  @doc "The query parameters `RevixWeb.ApiV1.Paging` reads."
  def page_params do
    [
      cursor: [
        in: :query,
        type: :string,
        description: "The last page's `next_cursor`; leave out for the first page"
      ],
      limit: [in: :query, type: :integer, description: "At most 100, default 50"]
    ]
  end

  def security(scope), do: [%{"oauth" => [scope]}]
end
