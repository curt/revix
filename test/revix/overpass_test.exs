defmodule Revix.OverpassTest do
  use ExUnit.Case, async: true

  alias Revix.Overpass

  describe "parse_elements/3" do
    test "parses node elements" do
      elements = %{
        "elements" => [
          %{
            "type" => "node",
            "id" => 123,
            "lat" => 40.001,
            "lon" => -105.001,
            "tags" => %{"name" => "Coffee Shop", "amenity" => "cafe"}
          }
        ]
      }

      assert [result] = Overpass.parse_elements(elements, 40.0, -105.0)
      assert result.name == "Coffee Shop"
      assert result.lat == 40.001
      assert result.lon == -105.001
      assert result.osm_type == :node
      assert result.osm_id == 123
      assert result.source == :osm
      assert result.id == nil
      assert is_float(result.distance)
      assert result.distance > 0
    end

    test "parses way elements using center coordinates" do
      elements = %{
        "elements" => [
          %{
            "type" => "way",
            "id" => 456,
            "center" => %{"lat" => 40.002, "lon" => -105.002},
            "tags" => %{"name" => "Big Building", "tourism" => "museum"}
          }
        ]
      }

      assert [result] = Overpass.parse_elements(elements, 40.0, -105.0)
      assert result.name == "Big Building"
      assert result.osm_type == :way
      assert result.osm_id == 456
      assert result.lat == 40.002
      assert result.lon == -105.002
    end

    test "parses relation elements using center coordinates" do
      elements = %{
        "elements" => [
          %{
            "type" => "relation",
            "id" => 789,
            "center" => %{"lat" => 40.003, "lon" => -105.003},
            "tags" => %{"name" => "Park Complex", "leisure" => "park"}
          }
        ]
      }

      assert [result] = Overpass.parse_elements(elements, 40.0, -105.0)
      assert result.osm_type == :relation
      assert result.osm_id == 789
    end

    test "skips elements without a name" do
      elements = %{
        "elements" => [
          %{
            "type" => "node",
            "id" => 111,
            "lat" => 40.001,
            "lon" => -105.001,
            "tags" => %{"amenity" => "bench"}
          }
        ]
      }

      assert [] = Overpass.parse_elements(elements, 40.0, -105.0)
    end

    test "sorts results by distance" do
      elements = %{
        "elements" => [
          %{
            "type" => "node",
            "id" => 1,
            "lat" => 40.01,
            "lon" => -105.01,
            "tags" => %{"name" => "Far"}
          },
          %{
            "type" => "node",
            "id" => 2,
            "lat" => 40.001,
            "lon" => -105.001,
            "tags" => %{"name" => "Near"}
          }
        ]
      }

      results = Overpass.parse_elements(elements, 40.0, -105.0)
      assert length(results) == 2
      assert Enum.at(results, 0).name == "Near"
      assert Enum.at(results, 1).name == "Far"
    end

    test "handles empty elements" do
      assert [] = Overpass.parse_elements(%{"elements" => []}, 40.0, -105.0)
    end

    test "handles missing elements key" do
      assert [] = Overpass.parse_elements(%{}, 40.0, -105.0)
    end

    test "uses the English name as the preferred name when it differs" do
      assert %{name: "Staroměstské náměstí", preferred_name: "Old Town Square"} =
               parse_one(%{"name" => "Staroměstské náměstí", "name:en" => "Old Town Square"})
    end

    test "falls back to int_name when there is no English name" do
      assert %{name: "東京駅", preferred_name: "Tokyo Station"} =
               parse_one(%{"name" => "東京駅", "int_name" => "Tokyo Station"})
    end

    test "prefers the English name over int_name" do
      assert %{preferred_name: "Old Town Square"} =
               parse_one(%{
                 "name" => "Staroměstské náměstí",
                 "name:en" => "Old Town Square",
                 "int_name" => "Staromestske namesti"
               })
    end

    test "has no preferred name when the English name equals the name, even if int_name differs" do
      assert %{preferred_name: nil} =
               parse_one(%{"name" => "Hostel", "name:en" => "Hostel", "int_name" => "Hostel Int"})
    end

    test "has no preferred name when int_name equals the name" do
      assert %{preferred_name: nil} = parse_one(%{"name" => "Cafe", "int_name" => "Cafe"})
    end

    test "has no preferred name when no alternate names exist" do
      assert %{preferred_name: nil} = parse_one(%{"name" => "Cafe"})
    end
  end

  describe "parse_elements/3 address and situation" do
    @country %{
      "type" => "relation",
      "id" => 148_838,
      "tags" => %{
        "name" => "United States",
        "boundary" => "administrative",
        "admin_level" => "2",
        "ISO3166-1:alpha2" => "US"
      }
    }
    @state %{
      "type" => "relation",
      "id" => 161_961,
      "tags" => %{
        "name" => "Colorado",
        "boundary" => "administrative",
        "admin_level" => "4",
        "ISO3166-2" => "US-CO"
      }
    }
    @city %{
      "type" => "relation",
      "id" => 112_311,
      "center" => %{"lat" => 40.02, "lon" => -105.25},
      "tags" => %{"name" => "Boulder", "boundary" => "administrative", "admin_level" => "8"}
    }
    @cafe %{
      "type" => "node",
      "id" => 1,
      "lat" => 40.0,
      "lon" => -105.0,
      "tags" => %{
        "name" => "Cafe",
        "amenity" => "cafe",
        "addr:housenumber" => "1",
        "addr:street" => "Pearl St"
      }
    }

    test "gives each result its address" do
      assert [%{address: %{street_address: "1 Pearl St"}}] =
               Overpass.parse_elements(%{"elements" => [@cafe]}, 40.0, -105.0)
    end

    test "keeps country and state boundaries out of the results" do
      results =
        Overpass.parse_elements(%{"elements" => [@country, @state, @city, @cafe]}, 40.0, -105.0)

      assert Enum.map(results, & &1.name) == ["Cafe", "Boulder"]
    end

    test "gives a result in the search point's city the situation of its boundaries" do
      cafe = put_in(@cafe, ["tags", "addr:city"], " boulder ")

      assert %{situation: situation} =
               %{"elements" => [@country, @state, @city, cafe]}
               |> Overpass.parse_elements(40.0, -105.0)
               |> Enum.find(&(&1.name == "Cafe"))

      assert situation == %{country: "us", city: "boulder", secondary: "co"}
    end

    test "does not give a result without addr:city the search point's situation" do
      results =
        Overpass.parse_elements(%{"elements" => [@country, @state, @city, @cafe]}, 40.0, -105.0)

      for result <- results do
        assert result.situation == %{}
      end
    end

    test "gives a result in another city only its own addr tags" do
      cafe =
        @cafe
        |> put_in(["tags", "addr:city"], "Louisville")
        |> put_in(["tags", "addr:country"], "US")

      assert %{situation: situation} =
               %{"elements" => [@country, @state, @city, cafe]}
               |> Overpass.parse_elements(40.0, -105.0)
               |> Enum.find(&(&1.name == "Cafe"))

      assert situation == %{country: "us", city: "Louisville"}
    end

    test "ignores relations that are not administrative boundaries" do
      political = %{
        "type" => "relation",
        "id" => 7,
        "tags" => %{"name" => "Ward 3", "boundary" => "political", "admin_level" => "8"}
      }

      cafe = put_in(@cafe, ["tags", "addr:city"], "Ward 3")

      assert [%{situation: situation}] =
               Overpass.parse_elements(
                 %{"elements" => [@country, political, cafe]},
                 40.0,
                 -105.0
               )

      assert situation == %{}
    end

    test "has an empty situation and address without boundaries or addr tags" do
      assert [%{situation: %{}, address: %{}}] = parse_one_list(%{"name" => "Cafe"})
    end
  end

  defp parse_one_list(tags), do: [parse_one(tags)]

  defp parse_one(tags) do
    [result] =
      Overpass.parse_elements(
        %{
          "elements" => [
            %{"type" => "node", "id" => 1, "lat" => 40.0, "lon" => -105.0, "tags" => tags}
          ]
        },
        40.0,
        -105.0
      )

    result
  end

  describe "parse_address/1" do
    test "maps OSM addr tags to postal address fields" do
      tags = %{
        "addr:housenumber" => "1600",
        "addr:street" => "Pennsylvania Avenue NW",
        "addr:city" => "Washington",
        "addr:state" => "DC",
        "addr:postcode" => "20500",
        "addr:country" => "US"
      }

      assert Overpass.parse_address(tags) == %{
               street_address: "1600 Pennsylvania Avenue NW",
               locality: "Washington",
               region: "DC",
               postal_code: "20500",
               country_name: "US"
             }
    end

    test "uses the street alone when there is no house number" do
      assert Overpass.parse_address(%{"addr:street" => "Pearl Street"}) ==
               %{street_address: "Pearl Street"}
    end

    test "falls back to addr:full when there is no street" do
      assert Overpass.parse_address(%{"addr:full" => "Km 3, Ruta 40", "addr:housenumber" => "9"}) ==
               %{street_address: "Km 3, Ruta 40"}
    end

    test "prefers the street over addr:full" do
      tags = %{
        "addr:full" => "Whole thing",
        "addr:street" => "Main St",
        "addr:housenumber" => "5"
      }

      assert Overpass.parse_address(tags) == %{street_address: "5 Main St"}
    end

    test "falls back to town, village, then place for the locality" do
      assert Overpass.parse_address(%{"addr:town" => "Nederland", "addr:village" => "V"}) ==
               %{locality: "Nederland"}

      assert Overpass.parse_address(%{"addr:village" => "Ward", "addr:place" => "P"}) ==
               %{locality: "Ward"}

      assert Overpass.parse_address(%{"addr:place" => "Eldora"}) == %{locality: "Eldora"}
    end

    test "falls back to the province for the region" do
      assert Overpass.parse_address(%{"addr:province" => "Ontario"}) == %{region: "Ontario"}

      assert Overpass.parse_address(%{"addr:state" => "CO", "addr:province" => "P"}) ==
               %{region: "CO"}
    end

    test "ignores blank tags" do
      assert Overpass.parse_address(%{"addr:city" => "  ", "addr:postcode" => ""}) == %{}
    end

    test "is empty without addr tags or tags at all" do
      assert Overpass.parse_address(%{"name" => "Somewhere"}) == %{}
      assert Overpass.parse_address(nil) == %{}
    end
  end

  describe "parse_situation/2" do
    @us [%{"admin_level" => "2", "ISO3166-1:alpha2" => "US", "name" => "United States"}]
    @colorado [%{"admin_level" => "4", "ISO3166-2" => "US-CO", "name" => "Colorado"}]
    @boulder [%{"admin_level" => "8", "name" => "Boulder"}]

    test "takes country, city, and US state from the enclosing boundaries" do
      assert Overpass.parse_situation(%{}, @us ++ @colorado ++ @boulder) ==
               %{country: "us", city: "Boulder", secondary: "co"}
    end

    test "prefers addr:city over the city boundary" do
      assert Overpass.parse_situation(%{"addr:city" => "Gunbarrel"}, @us ++ @boulder) ==
               %{country: "us", city: "Gunbarrel"}
    end

    test "prefers the country boundary over addr:country" do
      assert Overpass.parse_situation(%{"addr:country" => "CA"}, @us) == %{country: "us"}
    end

    test "falls back to addr:country without a country boundary" do
      assert Overpass.parse_situation(%{"addr:country" => "DE", "addr:city" => "Berlin"}, []) ==
               %{country: "de", city: "Berlin"}
    end

    test "rejects a country that is not two letters" do
      assert Overpass.parse_situation(%{"addr:country" => "USA", "addr:city" => "X"}, []) == %{}
    end

    test "has no secondary outside the United States" do
      boundaries = [
        %{"admin_level" => "2", "ISO3166-1:alpha2" => "FR"},
        %{"admin_level" => "4", "ISO3166-2" => "FR-IDF"},
        %{"admin_level" => "8", "name" => "Paris"}
      ]

      assert Overpass.parse_situation(%{}, boundaries) == %{country: "fr", city: "Paris"}
    end

    test "has no city without a country" do
      assert Overpass.parse_situation(%{"addr:city" => "Boulder"}, @colorado ++ @boulder) == %{}
    end

    test "has no secondary without a city" do
      assert Overpass.parse_situation(%{}, @us ++ @colorado) == %{country: "us"}
    end

    test "ignores a state code from another country" do
      boundaries = @us ++ [%{"admin_level" => "4", "ISO3166-2" => "MX-BCN"}] ++ @boulder
      assert Overpass.parse_situation(%{}, boundaries) == %{country: "us", city: "Boulder"}
    end

    test "is empty without tags or boundaries" do
      assert Overpass.parse_situation(nil, []) == %{}
    end
  end
end

defmodule Revix.OverpassSearchTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Revix.Overpass

  @moduletag :capture_log

  describe "search_nearby/3" do
    test "includes admin_level relations enclosing the point" do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "relation",
              "id" => 12345,
              "center" => %{"lat" => 40.0, "lon" => -105.0},
              "tags" => %{"name" => "Boulder County", "admin_level" => "6"}
            }
          ]
        })
      end)

      assert {:ok, [result]} = Overpass.search_nearby(40.0, -105.0, 500)
      assert result.name == "Boulder County"
      assert result.osm_type == :relation
      assert result.osm_id == 12345
    end

    test "defaults to English when no name language is configured" do
      original = Application.get_env(:revix, :overpass)
      Application.put_env(:revix, :overpass, Keyword.delete(original, :name_language))
      on_exit(fn -> Application.put_env(:revix, :overpass, original) end)

      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 1,
              "lat" => 40.0,
              "lon" => -105.0,
              "tags" => %{"name" => "Praha", "name:en" => "Prague", "name:de" => "Prag"}
            }
          ]
        })
      end)

      assert {:ok, [%{preferred_name: "Prague"}]} = Overpass.search_nearby(40.0, -105.0, 500)
    end

    test "uses the configured name language for the preferred name" do
      original = Application.get_env(:revix, :overpass)
      Application.put_env(:revix, :overpass, Keyword.put(original, :name_language, "de"))
      on_exit(fn -> Application.put_env(:revix, :overpass, original) end)

      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 1,
              "lat" => 40.0,
              "lon" => -105.0,
              "tags" => %{"name" => "Praha", "name:en" => "Prague", "name:de" => "Prag"}
            }
          ]
        })
      end)

      assert {:ok, [%{preferred_name: "Prag"}]} = Overpass.search_nearby(40.0, -105.0, 500)
    end

    test "logs failures with the search kind and duration" do
      Req.Test.stub(:overpass, fn conn -> Plug.Conn.send_resp(conn, 400, "parse error") end)

      log = capture_log(fn -> Overpass.search_nearby(40.0, -105.0, 500) end)

      assert log =~ ~r/\[overpass\] :search_nearby HTTP 400 \(\d+ms\): parse error/
    end

    test "logs a remark that accompanies partial results" do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "remark" => "runtime error: out of memory",
          "elements" => [
            %{
              "type" => "node",
              "id" => 1,
              "lat" => 40.0,
              "lon" => -105.0,
              "tags" => %{"name" => "P"}
            }
          ]
        })
      end)

      log = capture_log(fn -> Overpass.search_nearby(40.0, -105.0, 500) end)

      assert log =~ "[overpass] :search_nearby remark"
      assert log =~ "runtime error: out of memory"
    end

    test "returns {:error, :unexpected_body} for a non-JSON 200 response" do
      Req.Test.stub(:overpass, fn conn -> Req.Test.html(conn, "<html>busy</html>") end)

      assert {:error, :unexpected_body} = Overpass.search_nearby(40.0, -105.0, 500)
    end

    test "returns a remark error when Overpass reports one with no elements" do
      remark = "runtime error: Query timed out in \"query\" at line 3 after 15 seconds."

      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{"remark" => remark, "elements" => []})
      end)

      assert {:error, {:overpass_remark, ^remark}} = Overpass.search_nearby(40.0, -105.0, 500)
    end

    test "keeps partial results when a remark accompanies elements" do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "remark" => "runtime error: out of memory",
          "elements" => [
            %{
              "type" => "node",
              "id" => 1,
              "lat" => 40.001,
              "lon" => -105.001,
              "tags" => %{"name" => "Partial"}
            }
          ]
        })
      end)

      assert {:ok, [%{name: "Partial"}]} = Overpass.search_nearby(40.0, -105.0, 500)
    end

    test "requests only tags and center in the output" do
      stub_capturing_query()
      Overpass.search_nearby(40.0, -105.0, 500)

      assert_received {:query, query}
      assert query =~ "out tags center;"
      refute query =~ "out center;"
    end

    test "limits enclosing boundaries to local administrative levels" do
      stub_capturing_query()
      Overpass.search_nearby(40.0, -105.0, 500)

      assert_received {:query, query}

      assert query =~
               ~s|rel(pivot.containing)[name][boundary=administrative][admin_level~"^([6-9]\|10)$"];|
    end

    test "outputs the enclosing country and state boundaries after the results" do
      stub_capturing_query()
      Overpass.search_nearby(40.0, -105.0, 500)

      assert_received {:query, query}

      assert query =~
               ~s|out tags center;\nrel(pivot.containing)[boundary=administrative][admin_level~"^(2\|4)$"];\nout tags;|
    end

    test "runs the spatial search once without a regex key filter" do
      stub_capturing_query()
      Overpass.search_nearby(40.0, -105.0, 500)

      assert_received {:query, query}
      assert length(String.split(query, "around:")) == 2
      assert query =~ "nwr(around:500,40.0,-105.0)[name]->.named;"
      refute query =~ ~s|[~"|

      for filter <- ~w(nwr.named[tourism] nwr.named[amenity] nwr.named[historic]
                       nwr.named[leisure] nwr.named[shop] nwr.named[aeroway=aerodrome]
                       nwr.named[railway=station] node.named[highway=bus_stop]
                       node.named[railway=tram_stop]) do
        assert query =~ filter <> ";"
      end
    end

    test "declares a 10 second timeout and 64 MiB maxsize" do
      stub_capturing_query()
      Overpass.search_nearby(40.0, -105.0, 500)

      assert_received {:query, query}
      assert String.starts_with?(query, "[out:json][timeout:10][maxsize:67108864];")
    end

    test "retries a failed search only once" do
      calls = :counters.new(1, [])

      Req.Test.stub(:overpass, fn conn ->
        :counters.add(calls, 1, 1)
        Plug.Conn.send_resp(conn, 504, "Gateway Timeout")
      end)

      assert {:error, {:http_error, 504}} = Overpass.search_nearby(40.0, -105.0, 500)
      assert :counters.get(calls, 1) == 2
    end

    test "asks for a gzip-compressed response" do
      test_pid = self()

      Req.Test.stub(:overpass, fn conn ->
        send(test_pid, {:accept_encoding, Plug.Conn.get_req_header(conn, "accept-encoding")})
        Req.Test.json(conn, %{"elements" => []})
      end)

      Overpass.search_nearby(40.0, -105.0, 500)

      assert_received {:accept_encoding, [accept_encoding]}
      assert accept_encoding =~ "gzip"
    end

    test "decodes a gzip-compressed JSON response" do
      body =
        %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 42,
              "lat" => 40.0,
              "lon" => -105.0,
              "tags" => %{"name" => "Gzip Cafe"}
            }
          ]
        }
        |> Jason.encode!()
        |> :zlib.gzip()

      Req.Test.stub(:overpass, fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.put_resp_header("content-encoding", "gzip")
        |> Plug.Conn.send_resp(200, body)
      end)

      assert {:ok, [result]} = Overpass.search_nearby(40.0, -105.0, 500)
      assert result.name == "Gzip Cafe"
    end

    test "resolves enclosing areas outside the output set" do
      stub_capturing_query()
      Overpass.search_nearby(40.0, -105.0, 500)

      assert_received {:query, query}
      [before_union, union] = String.split(query, "\n(\n", parts: 2)

      assert before_union =~ "is_in(40.0,-105.0)->.containing;"
      refute union =~ "is_in("
      assert union =~ "rel(pivot.containing)"
    end
  end

  defp stub_capturing_query(body \\ %{"elements" => []}) do
    test_pid = self()

    Req.Test.stub(:overpass, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:query, URI.decode_query(raw)["data"]})
      Req.Test.json(conn, body)
    end)
  end
end

defmodule Revix.OverpassFetchTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Revix.Overpass

  @moduletag :capture_log

  describe "fetch_element/2" do
    test "returns name and coordinates for a node" do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 123,
              "lat" => 51.5,
              "lon" => -0.1,
              "tags" => %{"name" => "Some Cafe"}
            }
          ]
        })
      end)

      assert {:ok, %{name: "Some Cafe", lat: 51.5, lon: -0.1}} =
               Overpass.fetch_element(:node, 123)
    end

    test "returns the address and the situation of the enclosing boundaries" do
      stub_fetch_with_boundaries(
        %{
          "type" => "node",
          "id" => 123,
          "lat" => 40.0,
          "lon" => -105.25,
          "tags" => %{"name" => "Cafe", "addr:street" => "Pearl St", "addr:postcode" => "80302"}
        },
        {:ok,
         [
           %{"admin_level" => "2", "ISO3166-1:alpha2" => "US", "boundary" => "administrative"},
           %{"admin_level" => "4", "ISO3166-2" => "US-CO", "boundary" => "administrative"},
           %{"admin_level" => "8", "name" => "Boulder", "boundary" => "administrative"}
         ]}
      )

      assert {:ok, result} = Overpass.fetch_element(:node, 123)
      assert result.address == %{street_address: "Pearl St", postal_code: "80302"}
      assert result.situation == %{country: "us", city: "Boulder", secondary: "co"}
    end

    test "looks up the boundaries enclosing the element's center" do
      stub_fetch_with_boundaries(
        %{
          "type" => "way",
          "id" => 9,
          "center" => %{"lat" => 51.5, "lon" => -0.1},
          "tags" => %{"name" => "Some Hall"}
        },
        {:ok, []}
      )

      Overpass.fetch_element(:way, 9)

      assert_received {:boundary_query, query}
      assert query =~ "is_in(51.5,-0.1)->.a;"

      assert query =~
               ~s|rel(pivot.a)[boundary=administrative][admin_level~"^(2\|4\|8)$"];\nout tags;|
    end

    test "falls back to addr tags when the boundary lookup fails" do
      stub_fetch_with_boundaries(
        %{
          "type" => "node",
          "id" => 1,
          "lat" => 52.5,
          "lon" => 13.4,
          "tags" => %{"name" => "Cafe", "addr:city" => "Berlin", "addr:country" => "DE"}
        },
        :error
      )

      assert {:ok, %{name: "Cafe", situation: %{country: "de", city: "Berlin"}}} =
               Overpass.fetch_element(:node, 1)
    end

    test "gives the boundary lookup a 5 second timeout" do
      stub_fetch_with_boundaries(
        %{
          "type" => "node",
          "id" => 1,
          "lat" => 52.5,
          "lon" => 13.4,
          "tags" => %{"name" => "Cafe"}
        },
        {:ok, []}
      )

      Overpass.fetch_element(:node, 1)

      assert_received {:boundary_query, query}
      assert String.starts_with?(query, "[out:json][timeout:5][maxsize:67108864];")
    end

    test "does not retry a failed boundary lookup" do
      calls = :counters.new(1, [])

      Req.Test.stub(:overpass, fn conn ->
        {:ok, raw, conn} = Plug.Conn.read_body(conn)
        count_boundary_lookup(conn, URI.decode_query(raw)["data"], calls)
      end)

      assert {:ok, %{name: "Cafe", situation: %{}}} = Overpass.fetch_element(:node, 1)
      assert :counters.get(calls, 1) == 1
    end

    test "skips the boundary lookup when the element is not found" do
      stub_fetch_with_boundaries(nil, {:ok, []})

      assert {:error, :not_found} = Overpass.fetch_element(:node, 404)
      refute_received {:boundary_query, _}
    end

    test "returns center coordinates for a way" do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "way",
              "id" => 456,
              "center" => %{"lat" => 48.8, "lon" => 2.3},
              "tags" => %{"name" => "Big Museum"}
            }
          ]
        })
      end)

      assert {:ok, %{name: "Big Museum", lat: 48.8, lon: 2.3}} =
               Overpass.fetch_element(:way, 456)
    end

    test "returns center coordinates for a relation" do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "relation",
              "id" => 789,
              "center" => %{"lat" => 40.7, "lon" => -74.0},
              "tags" => %{"name" => "City Park"}
            }
          ]
        })
      end)

      assert {:ok, %{name: "City Park", lat: 40.7, lon: -74.0}} =
               Overpass.fetch_element(:relation, 789)
    end

    test "returns {:error, :not_found} on empty elements list" do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{"elements" => []})
      end)

      assert {:error, :not_found} = Overpass.fetch_element(:node, 999)
    end

    test "returns {:error, :not_found} when element has no name" do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 111,
              "lat" => 51.5,
              "lon" => -0.1,
              "tags" => %{"amenity" => "bench"}
            }
          ]
        })
      end)

      assert {:error, :not_found} = Overpass.fetch_element(:node, 111)
    end

    test "returns http error tuple on non-200 response after retrying" do
      calls = :counters.new(1, [])

      Req.Test.stub(:overpass, fn conn ->
        :counters.add(calls, 1, 1)

        conn
        |> Plug.Conn.put_status(429)
        |> Plug.Conn.send_resp(429, "Too Many Requests")
      end)

      assert {:error, {:http_error, 429}} = Overpass.fetch_element(:node, 123)
      assert :counters.get(calls, 1) == 3
    end

    test "succeeds when a transient failure is followed by a 200" do
      calls = :counters.new(1, [])

      Req.Test.stub(:overpass, fn conn ->
        {:ok, raw, conn} = Plug.Conn.read_body(conn)
        count_element_fetch(conn, URI.decode_query(raw)["data"], calls)
      end)

      assert {:ok, %{name: "Some Cafe"}} = Overpass.fetch_element(:node, 123)
      assert :counters.get(calls, 1) == 2
    end

    test "logs the status, retry-after, and body of a non-200 response" do
      Req.Test.stub(:overpass, fn conn ->
        conn
        |> Plug.Conn.put_resp_header("retry-after", "0")
        |> Plug.Conn.send_resp(429, "Too Many Requests")
      end)

      log = capture_log(fn -> Overpass.fetch_element(:node, 123) end)

      assert log =~ "[overpass] {:fetch, :node, 123} HTTP 429"
      assert log =~ "retry-after=0"
      assert log =~ "Too Many Requests"
    end

    test "logs transport errors" do
      Req.Test.stub(:overpass, fn conn -> Req.Test.transport_error(conn, :timeout) end)

      log = capture_log(fn -> Overpass.fetch_element(:node, 123) end)

      assert log =~ "[overpass] {:fetch, :node, 123} transport error"
      assert log =~ "reason: :timeout"
    end

    test "logs an Overpass remark" do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{"remark" => "runtime error: out of memory", "elements" => []})
      end)

      log = capture_log(fn -> Overpass.fetch_element(:node, 123) end)

      assert log =~ "[overpass] {:fetch, :node, 123} remark"
      assert log =~ "runtime error: out of memory"
    end

    test "logs an unexpected body" do
      Req.Test.stub(:overpass, fn conn -> Req.Test.html(conn, "<html>\n  busy\n</html>") end)

      log = capture_log(fn -> Overpass.fetch_element(:node, 123) end)

      assert log =~ "[overpass] {:fetch, :node, 123} unexpected body"
      assert log =~ "<html> busy </html>"
    end

    test "truncates long bodies in the log" do
      Req.Test.stub(:overpass, fn conn ->
        Plug.Conn.send_resp(conn, 400, String.duplicate("x", 2_000))
      end)

      log = capture_log(fn -> Overpass.fetch_element(:node, 123) end)

      [line] = log |> String.split("\n") |> Enum.filter(&(&1 =~ "[overpass]"))
      assert line =~ "xxxx"
      assert String.length(line) < 600
    end

    test "logs nothing at warning level on success" do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{
          "elements" => [
            %{
              "type" => "node",
              "id" => 1,
              "lat" => 51.5,
              "lon" => -0.1,
              "tags" => %{"name" => "Cafe"}
            }
          ]
        })
      end)

      log = capture_log([level: :warning], fn -> Overpass.fetch_element(:node, 1) end)

      refute log =~ "[overpass]"
    end

    test "logs a decoded JSON error body" do
      Req.Test.stub(:overpass, fn conn ->
        conn |> Plug.Conn.put_status(400) |> Req.Test.json(%{"error" => "bad query"})
      end)

      log = capture_log(fn -> Overpass.fetch_element(:node, 123) end)

      assert log =~ "[overpass] {:fetch, :node, 123} HTTP 400"
      assert log =~ ~s(%{"error" => "bad query"})
    end

    test "uses Req's default retry delay when none is configured" do
      original = Application.get_env(:revix, :overpass)
      Application.put_env(:revix, :overpass, Keyword.delete(original, :retry_delay))
      on_exit(fn -> Application.put_env(:revix, :overpass, original) end)

      Req.Test.stub(:overpass, fn conn -> respond_after_transient(conn, 2) end)

      assert {:ok, %{name: "Some Cafe"}} = Overpass.fetch_element(:node, 123)
    end

    test "does not retry a 400 bad request" do
      calls = :counters.new(1, [])

      Req.Test.stub(:overpass, fn conn ->
        :counters.add(calls, 1, 1)
        Plug.Conn.send_resp(conn, 400, "parse error")
      end)

      assert {:error, {:http_error, 400}} = Overpass.fetch_element(:node, 123)
      assert :counters.get(calls, 1) == 1
    end

    test "returns error tuple on transport error" do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.transport_error(conn, :timeout)
      end)

      assert {:error, _} = Overpass.fetch_element(:node, 123)
    end

    test "returns {:error, :unexpected_body} for a non-JSON 200 response" do
      Req.Test.stub(:overpass, fn conn -> Req.Test.html(conn, "<html>busy</html>") end)

      assert {:error, :unexpected_body} = Overpass.fetch_element(:node, 123)
    end

    test "returns a remark error when Overpass reports one with no elements" do
      Req.Test.stub(:overpass, fn conn ->
        Req.Test.json(conn, %{"remark" => "runtime error: out of memory", "elements" => []})
      end)

      assert {:error, {:overpass_remark, "runtime error: out of memory"}} =
               Overpass.fetch_element(:node, 123)
    end

    test "requests only tags and center with tight limits" do
      stub_capturing_query()
      Overpass.fetch_element(:way, 456)

      assert_received {:query, query}
      assert String.starts_with?(query, "[out:json][timeout:15][maxsize:67108864];")
      assert query =~ "way(456);"
      assert query =~ "out tags center;"
      refute query =~ "out center;"
    end
  end

  defp stub_capturing_query(body \\ %{"elements" => []}) do
    test_pid = self()

    Req.Test.stub(:overpass, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:query, URI.decode_query(raw)["data"]})
      Req.Test.json(conn, body)
    end)
  end

  describe "API endpoint" do
    setup do
      original = Application.get_env(:revix, :overpass)
      on_exit(fn -> Application.put_env(:revix, :overpass, original) end)
      %{original: original}
    end

    test "defaults to the public overpass-api.de interpreter", %{original: original} do
      Application.put_env(:revix, :overpass, Keyword.delete(original, :api_url))

      assert request_target() == {:https, "overpass-api.de", "/api/interpreter"}
    end

    test "appends /interpreter to a configured base URL", %{original: original} do
      put_api_url(original, "https://api.overpass.ch/v1/KEY")

      assert request_target() == {:https, "api.overpass.ch", "/v1/KEY/interpreter"}
    end

    test "ignores trailing slashes on the base URL", %{original: original} do
      for url <- ["https://api.overpass.ch/v1/KEY/", "https://api.overpass.ch/v1/KEY//"] do
        put_api_url(original, url)

        assert request_target() == {:https, "api.overpass.ch", "/v1/KEY/interpreter"}
      end
    end

    test "falls back to the default for a blank base URL", %{original: original} do
      for url <- ["", "   "] do
        put_api_url(original, url)

        assert request_target() == {:https, "overpass-api.de", "/api/interpreter"}
      end
    end

    test "trims surrounding whitespace from the base URL", %{original: original} do
      put_api_url(original, "  https://api.overpass.ch/v1/KEY/  ")

      assert request_target() == {:https, "api.overpass.ch", "/v1/KEY/interpreter"}
    end

    test "does not double an /interpreter suffix", %{original: original} do
      for url <- [
            "https://api.overpass.ch/v1/KEY/interpreter",
            "https://api.overpass.ch/v1/KEY/interpreter/"
          ] do
        put_api_url(original, url)

        assert request_target() == {:https, "api.overpass.ch", "/v1/KEY/interpreter"}
      end
    end

    test "never logs the API key", %{original: original} do
      put_api_url(original, "https://api.overpass.ch/v1/SECRETKEY")

      Req.Test.stub(:overpass, fn conn -> Plug.Conn.send_resp(conn, 500, "Server Error") end)
      http_log = capture_log(fn -> Overpass.fetch_element(:node, 123) end)

      Req.Test.stub(:overpass, fn conn -> Req.Test.transport_error(conn, :econnrefused) end)
      transport_log = capture_log(fn -> Overpass.search_nearby(40.0, -105.0, 500) end)

      assert http_log =~ "[overpass]"
      assert transport_log =~ "[overpass]"
      refute http_log =~ "SECRETKEY"
      refute transport_log =~ "SECRETKEY"
    end
  end

  describe "bearer token" do
    @custom_url "https://overpass.example.test/api"

    setup do
      original = Application.get_env(:revix, :overpass)
      on_exit(fn -> Application.put_env(:revix, :overpass, original) end)
      %{original: original}
    end

    test "sends the configured token as an Authorization header", %{original: original} do
      put_overpass_env(original, api_url: @custom_url, bearer_token: "secret-token-123")

      assert {"authorization", "Bearer secret-token-123"} in request_headers()
    end

    test "keeps the user-agent header alongside the token", %{original: original} do
      put_overpass_env(original, api_url: @custom_url, bearer_token: "secret-token-123")

      assert {"user-agent", user_agent} = List.keyfind(request_headers(), "user-agent", 0)
      assert user_agent =~ ~r{^revix/\S+ \(.*\)$}
    end

    test "trims surrounding whitespace from the token", %{original: original} do
      put_overpass_env(original, api_url: @custom_url, bearer_token: "  secret-token-123\n")

      assert {"authorization", "Bearer secret-token-123"} in request_headers()
    end

    test "omits the Authorization header when no token is configured", %{original: original} do
      put_overpass_env(original, api_url: @custom_url, bearer_token: nil)

      refute authorization_header?(request_headers())
    end

    for token <- ["", "   ", "\n"] do
      test "treats the blank token #{inspect(token)} as unconfigured", %{original: original} do
        put_overpass_env(original, api_url: @custom_url, bearer_token: unquote(token))

        refute authorization_header?(request_headers())
      end
    end

    for url <- [nil, "", "   "] do
      test "never sends the token to the default endpoint when api_url is #{inspect(url)}",
           %{original: original} do
        put_overpass_env(original, api_url: unquote(url), bearer_token: "secret-token-123")

        refute authorization_header?(request_headers())
      end
    end

    test "sends the token when the https scheme is uppercase", %{original: original} do
      put_overpass_env(original,
        api_url: "HTTPS://overpass.example.test/api",
        bearer_token: "secret-token-123"
      )

      assert {"authorization", "Bearer secret-token-123"} in request_headers()
    end

    test "never sends the token over plain http", %{original: original} do
      put_overpass_env(original,
        api_url: "http://overpass.example.test/api",
        bearer_token: "secret-token-123"
      )

      log = capture_log(fn -> refute authorization_header?(request_headers()) end)

      assert log =~ "bearer token not sent: OVERPASS_API_URL is not https"
      refute log =~ "secret-token-123"
    end

    for token <- ["secret\ntoken", "secret\ttoken", "secret token", "sécret-token"] do
      test "never sends or logs the malformed token #{inspect(token)}", %{original: original} do
        put_overpass_env(original, api_url: @custom_url, bearer_token: unquote(token))

        log = capture_log(fn -> refute authorization_header?(request_headers()) end)

        assert log =~ "bearer token not sent: it contains invalid characters"
        refute log =~ "cret"
      end
    end

    test "never logs the bearer token on an HTTP error", %{original: original} do
      put_overpass_env(original, api_url: @custom_url, bearer_token: "secret-token-123")

      Req.Test.stub(:overpass, fn conn -> Plug.Conn.send_resp(conn, 400, "parse error") end)
      log = capture_log(fn -> Overpass.fetch_element(:node, 123) end)

      assert log =~ "[overpass] {:fetch, :node, 123} HTTP 400"
      refute log =~ "secret-token-123"
    end

    test "never logs the bearer token while retrying", %{original: original} do
      put_overpass_env(original, api_url: @custom_url, bearer_token: "secret-token-123")

      Req.Test.stub(:overpass, fn conn -> Plug.Conn.send_resp(conn, 503, "busy") end)
      log = capture_log(fn -> Overpass.fetch_element(:node, 123) end)

      assert log =~ "[overpass] {:fetch, :node, 123} HTTP 503"
      refute log =~ "secret-token-123"
    end

    test "never logs the bearer token on a transport error", %{original: original} do
      put_overpass_env(original, api_url: @custom_url, bearer_token: "secret-token-123")

      Req.Test.stub(:overpass, fn conn -> Req.Test.transport_error(conn, :timeout) end)
      log = capture_log(fn -> Overpass.fetch_element(:node, 123) end)

      assert log =~ "[overpass] {:fetch, :node, 123} transport error"
      refute log =~ "secret-token-123"
    end
  end

  defp put_api_url(original, url) do
    Application.put_env(:revix, :overpass, Keyword.put(original, :api_url, url))
  end

  defp put_overpass_env(original, overrides) do
    Application.put_env(:revix, :overpass, Keyword.merge(original, overrides))
  end

  defp request_headers do
    test_pid = self()

    Req.Test.stub(:overpass, fn conn ->
      send(test_pid, {:headers, conn.req_headers})
      Req.Test.json(conn, %{"elements" => []})
    end)

    assert {:error, :not_found} = Overpass.fetch_element(:node, 1)
    assert_received {:headers, headers}
    headers
  end

  defp authorization_header?(headers), do: Enum.any?(headers, &(elem(&1, 0) == "authorization"))

  defp request_target do
    test_pid = self()

    Req.Test.stub(:overpass, fn conn ->
      send(test_pid, {:target, {conn.scheme, conn.host, conn.request_path}})
      Req.Test.json(conn, %{"elements" => []})
    end)

    Overpass.fetch_element(:node, 1)
    assert_received {:target, target}
    target
  end

  defp respond_after_transient(conn, 1), do: Plug.Conn.send_resp(conn, 504, "Gateway Timeout")

  defp respond_after_transient(conn, _attempt) do
    Req.Test.json(conn, %{
      "elements" => [
        %{
          "type" => "node",
          "id" => 123,
          "lat" => 51.5,
          "lon" => -0.1,
          "tags" => %{"name" => "Some Cafe"}
        }
      ]
    })
  end

  defp stub_fetch_with_boundaries(element, boundaries) do
    test_pid = self()

    Req.Test.stub(:overpass, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      query = URI.decode_query(raw)["data"]
      respond_to_fetch(conn, query, element, boundaries, test_pid)
    end)
  end

  defp respond_to_fetch(conn, query, element, boundaries, test_pid) do
    if query =~ "is_in(" do
      send(test_pid, {:boundary_query, query})
      respond_with_boundaries(conn, boundaries)
    else
      Req.Test.json(conn, %{"elements" => List.wrap(element)})
    end
  end

  defp respond_with_boundaries(conn, :error), do: Plug.Conn.send_resp(conn, 400, "bad")

  defp respond_with_boundaries(conn, {:ok, tags_list}) do
    elements = Enum.map(tags_list, &%{"type" => "relation", "id" => 1, "tags" => &1})
    Req.Test.json(conn, %{"elements" => elements})
  end

  defp count_boundary_lookup(conn, query, calls) do
    if query =~ "is_in(" do
      :counters.add(calls, 1, 1)
      Plug.Conn.send_resp(conn, 504, "Gateway Timeout")
    else
      Req.Test.json(conn, %{
        "elements" => [
          %{
            "type" => "node",
            "id" => 1,
            "lat" => 52.5,
            "lon" => 13.4,
            "tags" => %{"name" => "Cafe"}
          }
        ]
      })
    end
  end

  # The boundary lookup that follows a found element is not a fetch attempt.
  defp count_element_fetch(conn, query, calls) do
    if query =~ "is_in(" do
      Req.Test.json(conn, %{"elements" => []})
    else
      :counters.add(calls, 1, 1)
      respond_after_transient(conn, :counters.get(calls, 1))
    end
  end
end
