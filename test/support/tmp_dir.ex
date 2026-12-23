defmodule Revix.TmpDir do
  @moduledoc """
  Temporary directories for tests. ExUnit's `:tmp_dir` tag names them after the
  test, so two runs of it at once, as under Mutare, would share one.
  """

  @doc "Creates a directory that is removed when the test ends."
  def tmp_dir! do
    dir = Path.join(System.tmp_dir!(), "revix_test_#{Revix.Ecto.Base58Id.autogenerate()}")
    File.mkdir_p!(dir)
    ExUnit.Callbacks.on_exit(fn -> File.rm_rf(dir) end)
    dir
  end
end
