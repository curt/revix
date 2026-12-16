defmodule Revix.Ecto.Enum do
  @moduledoc """
  Builds a string-backed Ecto type for a fixed list of atoms:
  `use Revix.Ecto.Enum, values: [:a, :b]`. With `cast_strings: true`,
  `cast/1` also takes their names, as form params carry them.
  """

  defmacro __using__(opts) do
    quote bind_quoted: [
            values: Keyword.fetch!(opts, :values),
            cast_strings: Keyword.get(opts, :cast_strings, false)
          ] do
      use Ecto.Type

      def type, do: :string

      def values, do: unquote(values)

      for value <- values do
        def cast(unquote(value)), do: {:ok, unquote(value)}
      end

      if cast_strings do
        for value <- values do
          def cast(unquote(Atom.to_string(value))), do: {:ok, unquote(value)}
        end
      end

      def cast(_), do: :error

      for value <- values do
        def load(unquote(Atom.to_string(value))), do: {:ok, unquote(value)}
      end

      def load(_), do: :error

      for value <- values do
        def dump(unquote(value)), do: {:ok, unquote(Atom.to_string(value))}
      end

      def dump(_), do: :error
    end
  end
end
