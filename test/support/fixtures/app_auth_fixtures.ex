defmodule Revix.AppAuthFixtures do
  @moduledoc """
  Test helpers for OAuth codes and grants.
  """

  alias Revix.AppAuth

  # RFC 7636, Appendix B.
  def code_verifier, do: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
  def code_challenge, do: "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"

  def authorize_params(attrs \\ %{}) do
    Enum.into(attrs, %{
      "response_type" => "code",
      "client_id" => "revix-ios",
      "redirect_uri" => "revix://oauth/callback",
      "scope" => "read write",
      "state" => "xyz",
      "code_challenge" => code_challenge(),
      "code_challenge_method" => "S256"
    })
  end

  @doc "Creates a code for `scope` and returns it."
  def code_fixture(scope, attrs \\ %{}, opts \\ []) do
    {:ok, request} = AppAuth.validate_authorization(authorize_params(attrs))
    {:ok, code} = AppAuth.create_code(scope, request, opts)
    code
  end

  def token_params(code, attrs \\ %{}) do
    Enum.into(attrs, %{
      "grant_type" => "authorization_code",
      "code" => code,
      "client_id" => "revix-ios",
      "redirect_uri" => "revix://oauth/callback",
      "code_verifier" => code_verifier()
    })
  end

  @doc "Signs `scope`'s person in to the app and returns the token response."
  def grant_fixture(scope, attrs \\ %{}, opts \\ []) do
    {:ok, tokens} =
      scope |> code_fixture(attrs, opts) |> token_params() |> AppAuth.exchange_code(opts)

    tokens
  end
end
