defmodule Revix.Ecto.BlockKind do
  use Ecto.Type

  def type, do: :string

  def cast(:user), do: {:ok, :user}
  def cast(:domain), do: {:ok, :domain}
  def cast("user"), do: {:ok, :user}
  def cast("domain"), do: {:ok, :domain}
  def cast(_), do: :error

  def load("user"), do: {:ok, :user}
  def load("domain"), do: {:ok, :domain}
  def load(_), do: :error

  def dump(:user), do: {:ok, "user"}
  def dump(:domain), do: {:ok, "domain"}
  def dump(_), do: :error

  def values, do: [:user, :domain]
end
