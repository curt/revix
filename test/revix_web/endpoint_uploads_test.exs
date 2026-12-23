defmodule RevixWeb.EndpointUploadsTest do
  # Changes the global Waffle prefix.
  use RevixWeb.ConnCase, async: false

  setup do
    tmp_dir = Revix.TmpDir.tmp_dir!()
    previous = Application.get_env(:waffle, :storage_dir_prefix)
    Application.put_env(:waffle, :storage_dir_prefix, tmp_dir)
    on_exit(fn -> Application.put_env(:waffle, :storage_dir_prefix, previous) end)
    %{tmp_dir: tmp_dir}
  end

  test "serves uploads from the configured Waffle prefix", %{conn: conn, tmp_dir: tmp_dir} do
    File.mkdir_p!(Path.join(tmp_dir, "uploads/people/abc"))
    File.write!(Path.join(tmp_dir, "uploads/people/abc/a.txt"), "hello")

    assert conn |> get("/uploads/people/abc/a.txt") |> response(200) == "hello"
  end

  test "resolves a relative prefix against the working directory" do
    Application.put_env(:waffle, :storage_dir_prefix, "priv/waffle/public")

    assert RevixWeb.Endpoint.uploads_dir() ==
             Path.join(File.cwd!(), "priv/waffle/public/uploads")
  end
end
