defmodule Revix.EmailDomain.Resolver do
  @moduledoc "DNS lookups for `Revix.EmailDomain`, swappable in tests."

  @doc "Record data for `domain` of `type` (`:mx`, `:a` or `:aaaa`)."
  @callback resolve(domain :: String.t(), type :: :mx | :a | :aaaa) ::
              {:ok, list()} | {:error, term()}
end
