defmodule RevixWeb.ApiSpec do
  @moduledoc """
  The OpenAPI document for the app API under `/api/v1`, served at
  `/api/v1/openapi.json`. App clients are generated from it, so every
  operation and schema is declared here or in the `RevixWeb.ApiV1`
  controllers.
  """
  @behaviour OpenApiSpex.OpenApi

  alias OpenApiSpex.{Components, Info, OAuthFlow, OAuthFlows, OpenApi, Paths}
  alias OpenApiSpex.{SecurityScheme, Server}
  alias RevixWeb.CanonicalRoutes

  @impl OpenApiSpex.OpenApi
  def spec do
    %OpenApi{
      servers: [Server.from_endpoint(RevixWeb.Endpoint)],
      info: %Info{
        title: "Revix app API",
        version: "1.0",
        description:
          "Check-ins, posts and a timeline for native apps. Authenticate with an OAuth access token " <>
            "(authorization code with PKCE); see `/.well-known/oauth-authorization-server`."
      },
      paths: app_paths(),
      components: %Components{
        securitySchemes: %{
          "oauth" => %SecurityScheme{
            type: "oauth2",
            flows: %OAuthFlows{
              authorizationCode: %OAuthFlow{
                authorizationUrl: CanonicalRoutes.oauth_url(:authorize),
                tokenUrl: CanonicalRoutes.oauth_url(:token),
                refreshUrl: CanonicalRoutes.oauth_url(:token),
                scopes: %{
                  "read" => "Read your entries and timeline",
                  "write" => "Write your entries, like and reply"
                }
              }
            }
          }
        }
      }
    }
    |> OpenApiSpex.resolve_schema_modules()
  end

  defp app_paths do
    RevixWeb.Router.__routes__()
    |> Enum.filter(&String.starts_with?(&1.path, "/api/v1/"))
    |> Paths.from_routes()
  end
end
