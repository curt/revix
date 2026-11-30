defmodule RevixWeb.TraceNewLiveTest do
  use RevixWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Revix.TracesFixtures

  alias Revix.People
  alias Revix.Repo
  alias Revix.Traces.Trace

  defp upload(view, name, path) do
    view
    |> file_input("#trace-form", :gpx, [
      %{name: name, content: File.read!(path), type: "application/gpx+xml"}
    ])
    |> render_upload(name)
  end

  test "signed-out visitors are sent to sign in", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/people/signin"}}} = live(conn, ~p"/traces/new")
  end

  describe "a person without the contributor role" do
    setup :register_and_log_in_person

    test "is turned away", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/traces", flash: %{"error" => error}}}} =
               live(conn, ~p"/traces/new")

      assert error =~ "contributors"
    end
  end

  describe "a contributor" do
    setup [:register_and_log_in_person, :cleanup_stored_traces]

    setup %{person: person} do
      People.set_person_role(person, :contributor)
      :ok
    end

    test "uploads a GPX file and goes on to edit its waypoints", %{conn: conn, person: person} do
      {:ok, view, html} = live(conn, ~p"/traces/new")
      assert html =~ "Upload a trace"

      render_hook(view, "set_timezone", %{"timezone" => "America/Denver"})
      upload(view, "walk.gpx", walk_gpx_path())

      assert {:error, {:redirect, %{to: to}}} =
               view |> form("#trace-form", trace: %{name: "Mesa Loop"}) |> render_submit()

      [trace] = Repo.all(Trace)
      assert to == ~p"/traces/#{trace.id}/edit"
      assert %Trace{name: "Mesa Loop", starts_tz: "America/Denver"} = trace
      assert trace.author_uri == person.uri
    end

    test "uses the browser's time zone unless another is chosen", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/traces/new")
      render_hook(view, "set_timezone", %{"timezone" => "Europe/Paris"})

      assert has_element?(
               view,
               ~s(select[name="trace[timezone]"] option[value="Europe/Paris"][selected])
             )

      upload(view, "walk.gpx", walk_gpx_path())

      view
      |> form("#trace-form", trace: %{name: "", timezone: "America/Phoenix"})
      |> render_submit()

      assert [%Trace{starts_tz: "America/Phoenix", starts_at_local: ~N[2026-05-08 07:00:00]}] =
               Repo.all(Trace)
    end

    test "shows UTC until the browser reports its time zone", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/traces/new")

      assert has_element?(
               view,
               ~s(select[name="trace[timezone]"] option[value="Etc/UTC"][selected])
             )
    end

    test "keeps a chosen time zone when the browser reports its own", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/traces/new")

      view |> form("#trace-form", trace: %{timezone: "America/Phoenix"}) |> render_change()
      render_hook(view, "set_timezone", %{"timezone" => "Europe/Paris"})

      assert has_element?(
               view,
               ~s(select[name="trace[timezone]"] option[value="America/Phoenix"][selected])
             )
    end

    test "falls back to the file's name when no name is given", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/traces/new")
      upload(view, "walk.gpx", walk_gpx_path())
      view |> form("#trace-form", trace: %{name: ""}) |> render_submit()

      assert [%Trace{name: "Walk with stops", starts_tz: "Etc/UTC"}] = Repo.all(Trace)
    end

    test "asks for a file before submitting", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/traces/new")

      html = view |> form("#trace-form", trace: %{name: "Nothing"}) |> render_submit()

      assert html =~ "Choose a GPX file"
      assert Repo.all(Trace) == []
    end

    test "explains a file that is not GPX", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/traces/new")
      upload(view, "photo.gpx", Path.expand("../../support/fixtures/test.jpg", __DIR__))

      html = view |> form("#trace-form", trace: %{name: ""}) |> render_submit()

      assert html =~ "isn&#39;t a GPX file"
      assert Repo.all(Trace) == []
    end

    test "explains a GPX file without times", %{conn: conn} do
      path = Path.join(System.tmp_dir!(), "untimed_#{System.unique_integer([:positive])}.gpx")

      File.write!(
        path,
        ~s(<?xml version="1.0"?><gpx version="1.1"><trk><trkseg><trkpt lat="40" lon="-105"/></trkseg></trk></gpx>)
      )

      on_exit(fn -> File.rm(path) end)

      {:ok, view, _html} = live(conn, ~p"/traces/new")
      upload(view, "untimed.gpx", path)

      html = view |> form("#trace-form", trace: %{name: ""}) |> render_submit()

      assert html =~ "no timestamps"
      assert Repo.all(Trace) == []
    end

    test "keeps the typed name while validating", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/traces/new")

      view |> form("#trace-form", trace: %{name: "Half typed"}) |> render_change()

      assert has_element?(view, ~s(input[name="trace[name]"][value="Half typed"]))
    end

    test "explains malformed GPX", %{conn: conn} do
      path = Path.join(System.tmp_dir!(), "broken_#{System.unique_integer([:positive])}.gpx")
      File.write!(path, ~s(<?xml version="1.0"?><gpx version="1.1"><trk><trkseg>))
      on_exit(fn -> File.rm(path) end)

      {:ok, view, _html} = live(conn, ~p"/traces/new")
      upload(view, "broken.gpx", path)

      assert view |> form("#trace-form", trace: %{name: ""}) |> render_submit() =~
               "couldn&#39;t be read"
    end

    test "explains an unknown time zone", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/traces/new")
      upload(view, "walk.gpx", walk_gpx_path())

      html =
        render_submit(view, "save", %{"trace" => %{"name" => "", "timezone" => "Mars/Olympus"}})

      assert html =~ "time zone"
      assert Repo.all(Trace) == []
    end

    test "can cancel a chosen file", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/traces/new")
      upload(view, "walk.gpx", walk_gpx_path())
      view |> element("#gpx-entries button[phx-click=cancel_upload]") |> render_click()

      refute has_element?(view, "#gpx-entries li")
    end
  end

  describe "the owner" do
    setup :register_and_log_in_person

    test "may upload", %{conn: conn, person: person} do
      People.set_person_role(person, :owner)
      assert {:ok, _view, _html} = live(conn, ~p"/traces/new")
    end
  end
end
