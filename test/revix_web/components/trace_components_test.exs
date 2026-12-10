defmodule RevixWeb.TraceComponentsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest
  import RevixWeb.TraceComponents

  # Components render inside a request, where RevixWeb.Plugs.PutLocale has run.
  setup do
    RevixWeb.Locale.put("en")
  end

  test "format_distance/1 uses meters for anything that would round below 1.0 km" do
    assert format_distance(0.0) == "0 m"
    assert format_distance(949.4) == "949 m"
    assert format_distance(949.6) == "950 m"
    assert format_distance(950.0) == "1.0 km"
    assert format_distance(999.4) == "1.0 km"
    assert format_distance(1000.0) == "1.0 km"
    assert format_distance(12_345.0) == "12.3 km"
  end

  test "upload_error_message/1 explains each refusal" do
    assert upload_error_message(:too_large) =~ "too large"
    assert upload_error_message(:too_many_files) =~ "Too many"
    assert upload_error_message(:not_accepted) =~ "GPX"
    assert upload_error_message(:external_client_failure) =~ "external_client_failure"
  end

  test "trace_list/1 renders nothing for no traces" do
    assert render_component(&trace_list/1, traces: [], title: "Traces") == ""
  end

  test "trace_list/1 links each trace with its date and distance" do
    trace = %{
      id: "abc12345678",
      name: "Mesa Loop",
      starts_at_local: ~N[2026-05-08 08:00:00],
      distance_meters: 850.0,
      author: nil
    }

    html = render_component(&trace_list/1, traces: [trace], title: "Traces")

    assert html =~ "Traces"
    assert html =~ ~s(href="/traces/abc12345678")
    assert html =~ "Mesa Loop"
    assert html =~ "2026-05-08 · 850 m"
    refute html =~ "<img"
  end

  test "trace_list/1 shows each trace's author avatar" do
    author = %Revix.People.Person{id: "abc12345678", display_name: "Ada Walker", avatar: nil}

    trace = %{
      id: "def12345678",
      name: "Mesa Loop",
      starts_at_local: ~N[2026-05-08 08:00:00],
      distance_meters: 850.0,
      author: author
    }

    [img] =
      render_component(&trace_list/1, traces: [trace])
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s(a[href="/traces/def12345678"] img))
      |> Enum.to_list()

    assert LazyHTML.attribute(img, "alt") == ["Ada Walker"]
  end

  @mf2_trace %{
    id: "ghi12345678",
    name: "Mesa Loop",
    starts_at_local: ~N[2026-05-08 08:00:00],
    distance_meters: 850.0,
    author: nil
  }

  test "trace_list/1 marks each trace's url and name inside its item microformat" do
    html =
      render_component(&trace_list/1, traces: [@mf2_trace], item_class: "h-entry")
      |> LazyHTML.from_fragment()

    assert html |> LazyHTML.query(".h-entry .u-url") |> LazyHTML.attribute("href") ==
             ["/traces/ghi12345678"]

    assert html |> LazyHTML.query(".h-entry .p-name") |> LazyHTML.text() == "Mesa Loop"
  end

  test "trace_list/1 has no mf2 properties without an item microformat" do
    html = render_component(&trace_list/1, traces: [@mf2_trace])

    refute html =~ "u-url"
    refute html =~ "p-name"
  end
end
