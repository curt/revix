defmodule RevixWeb.ApiSchemas do
  @moduledoc """
  OpenAPI schemas for the app API's request and response bodies; see
  `RevixWeb.ApiSpec`. Datetimes ending `_local` are wall-clock times without
  an offset, read in the matching `_tz` zone.
  """

  require OpenApiSpex

  alias OpenApiSpex.Schema
  alias RevixWeb.ApiSchemas.Fields

  defmodule Error do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "Error",
      type: :object,
      required: [:error],
      properties: %{
        error: %Schema{
          type: :string,
          description:
            "invalid, missing, not_found, forbidden, not_draft, not_published, self_like, " <>
              "invalid_token, insufficient_scope, rate_limited",
          example: "invalid"
        },
        details: %Schema{
          type: :object,
          description:
            "For `invalid`, messages by field; for `missing`, the `kind` and `id` not found",
          additionalProperties: true
        }
      }
    })
  end

  defmodule Person do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "Person",
      type: :object,
      required: [:id, :uri, :url, :username, :display_name, :avatar_url, :role],
      properties: %{
        id: %Schema{type: :string},
        uri: %Schema{type: :string, format: :uri},
        url: %Schema{type: :string, format: :uri},
        username: Fields.nullable_string(),
        display_name: Fields.nullable_string(),
        avatar_url: %Schema{type: :string},
        role: %Schema{type: :string, enum: ["user", "contributor", "owner"]}
      }
    })
  end

  defmodule Place do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "Place",
      type: :object,
      required: [:id, :uri, :url, :name, :latitude, :longitude],
      properties: %{
        id: %Schema{type: :string},
        uri: %Schema{type: :string, format: :uri},
        url: %Schema{type: :string, format: :uri},
        name: %Schema{type: :string},
        latitude: %Schema{type: :number},
        longitude: %Schema{type: :number},
        street_address: Fields.nullable_string(),
        locality: Fields.nullable_string(),
        country: Fields.nullable_string()
      }
    })
  end

  defmodule NearbyPlace do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "NearbyPlace",
      description:
        "A search result: a local place (`db`) or an OpenStreetMap element (`osm`). " <>
          "Pass its `token` to resolve it to a place.",
      type: :object,
      required: [:source, :id, :name, :latitude, :longitude, :distance, :token],
      properties: %{
        source: %Schema{type: :string, enum: ["db", "osm"]},
        id: %Schema{type: :string, nullable: true, description: "A local place's id"},
        name: %Schema{type: :string},
        preferred_name: Fields.nullable_string(),
        latitude: %Schema{type: :number},
        longitude: %Schema{type: :number},
        distance: %Schema{type: :number, description: "Meters from the search point"},
        token: %Schema{type: :string, description: "Valid for an hour"}
      }
    })
  end

  defmodule NearbyPlaces do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "NearbyPlaces",
      type: :object,
      required: [:places, :osm_available],
      properties: %{
        places: %Schema{type: :array, items: RevixWeb.ApiSchemas.NearbyPlace},
        osm_available: %Schema{
          type: :boolean,
          description: "False when OpenStreetMap couldn't be searched; local places still come"
        }
      }
    })
  end

  defmodule PlaceResolve do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "PlaceResolve",
      type: :object,
      required: [:token],
      properties: %{token: %Schema{type: :string, description: "A NearbyPlace token"}}
    })
  end

  defmodule Image do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "Image",
      type: :object,
      required: [:id, :url, :thumb_url, :alt, :caption],
      properties: %{
        id: %Schema{type: :string},
        url: %Schema{type: :string, description: "The large version"},
        thumb_url: %Schema{type: :string},
        alt: Fields.nullable_string(),
        caption: Fields.nullable_string()
      }
    })
  end

  defmodule ImageUpload do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "ImageUpload",
      type: :object,
      required: [:file],
      properties: %{
        file: %Schema{
          type: :string,
          format: :binary,
          description: "JPEG, PNG, GIF or WebP, up to 20 MB"
        },
        alt: %Schema{type: :string},
        caption: %Schema{type: :string, description: "Markdown"}
      }
    })
  end

  defmodule Tag do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "Tag",
      type: :object,
      required: [:id, :name],
      properties: %{id: %Schema{type: :string}, name: %Schema{type: :string}}
    })
  end

  defmodule Entry do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "Entry",
      description:
        "A check-in, a post, or a note: a reply, or what another server publishes. A " <>
          "check-in has `place` and `starts_at_*`; the others have `places`.",
      type: :object,
      required: [
        :id,
        :type,
        :uri,
        :url,
        :draft,
        :visibility,
        :name,
        :content,
        :content_html,
        :images,
        :tags,
        :companions,
        :like_count,
        :liked,
        :reply_count
      ],
      properties: %{
        id: %Schema{type: :string},
        type: %Schema{type: :string, enum: ["checkin", "post", "note"]},
        uri: %Schema{type: :string, format: :uri},
        url: %Schema{type: :string, format: :uri},
        author: Fields.author(),
        draft: %Schema{type: :boolean},
        visibility: Fields.visibility(),
        name: Fields.nullable_string(),
        content: %Schema{
          type: :string,
          nullable: true,
          description: "Markdown; null for entries from other servers"
        },
        content_html: %Schema{
          type: :string,
          nullable: true,
          description: "Sanitized HTML, inline photos as figures"
        },
        published_at_utc: Fields.utc_time(),
        published_at_local: Fields.nullable_local_time(),
        published_tz: Fields.nullable_string(),
        starts_at_utc: Fields.utc_time(),
        starts_at_local: Fields.nullable_local_time(),
        starts_tz: Fields.nullable_string(),
        place: %Schema{allOf: [RevixWeb.ApiSchemas.Place], nullable: true},
        places: %Schema{type: :array, items: RevixWeb.ApiSchemas.Place},
        images: %Schema{type: :array, items: RevixWeb.ApiSchemas.Image},
        tags: %Schema{type: :array, items: RevixWeb.ApiSchemas.Tag},
        companions: %Schema{type: :array, items: RevixWeb.ApiSchemas.Person},
        like_count: %Schema{type: :integer},
        liked: Fields.liked(),
        reply_count: %Schema{
          type: :integer,
          description: "Replies at any depth, leaving out deleted ones"
        }
      }
    })
  end

  defmodule Entries do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "Entries",
      type: :object,
      required: [:entries],
      properties: %{entries: %Schema{type: :array, items: RevixWeb.ApiSchemas.Entry}}
    })
  end

  defmodule Timeline do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "Timeline",
      type: :object,
      required: [:entries, :next_cursor],
      properties: %{
        entries: %Schema{type: :array, items: RevixWeb.ApiSchemas.Entry},
        next_cursor: Fields.next_cursor()
      }
    })
  end

  defmodule Reply do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "Reply",
      description: "A deleted reply keeps its place, with no author, content, times or images.",
      type: :object,
      required: [
        :id,
        :in_reply_to_id,
        :depth,
        :deleted,
        :content_html,
        :images,
        :like_count,
        :liked
      ],
      properties: %{
        id: %Schema{type: :string},
        in_reply_to_id: %Schema{
          type: :string,
          nullable: true,
          description:
            "The reply it answers, or the entry itself; null when that isn't on this server"
        },
        depth: %Schema{
          type: :integer,
          description:
            "How far to indent: 0 for a reply to the entry itself, or to one not listed"
        },
        deleted: %Schema{type: :boolean},
        author: Fields.author(),
        content_html: %Schema{type: :string, nullable: true, description: "Sanitized HTML"},
        published_at_utc: Fields.utc_time(),
        published_at_local: Fields.nullable_local_time(),
        published_tz: Fields.nullable_string(),
        images: %Schema{type: :array, items: RevixWeb.ApiSchemas.Image},
        like_count: %Schema{type: :integer},
        liked: Fields.liked()
      }
    })
  end

  defmodule Replies do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "Replies",
      type: :object,
      required: [:replies, :reply_max_length],
      properties: %{
        replies: %Schema{
          type: :array,
          items: RevixWeb.ApiSchemas.Reply,
          description: "Each reply is followed by the replies to it, oldest first"
        },
        reply_max_length: %Schema{
          type: :integer,
          nullable: true,
          description:
            "The longest reply you may post, in characters as a reader counts them (grapheme " <>
              "clusters); null for no limit"
        }
      }
    })
  end

  defmodule ReplyCreate do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "ReplyCreate",
      type: :object,
      required: [:content, :published_tz],
      properties: %{
        content: %Schema{
          type: :string,
          description: "Markdown, not blank, at most the listing's `reply_max_length`"
        },
        published_tz: Fields.current_tz()
      }
    })
  end

  defmodule EntryLike do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "EntryLike",
      type: :object,
      required: [:published_tz],
      properties: %{published_tz: Fields.current_tz()}
    })
  end

  defmodule LikeState do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "LikeState",
      type: :object,
      required: [:liked, :like_count],
      properties: %{liked: Fields.liked(), like_count: %Schema{type: :integer}}
    })
  end

  defmodule Likes do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "Likes",
      type: :object,
      required: [:people, :next_cursor],
      properties: %{
        people: %Schema{type: :array, items: RevixWeb.ApiSchemas.Person},
        next_cursor: Fields.next_cursor()
      }
    })
  end

  defmodule References do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "References",
      type: :object,
      properties: %{
        image_ids: %Schema{
          type: :array,
          items: %Schema{type: :string},
          maxItems: 64,
          description: "Your uploaded images, in order. On update, replaces them."
        },
        tags: %Schema{
          type: :array,
          items: %Schema{type: :string},
          maxItems: 64,
          description: "Tag names, created if new (contributors only). On update, replaces them."
        }
      }
    })
  end

  defmodule CheckinCreate do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "CheckinCreate",
      allOf: [
        RevixWeb.ApiSchemas.References,
        %Schema{
          type: :object,
          required: [:place_id, :starts_at_local, :starts_tz],
          properties: %{
            place_id: %Schema{type: :string, description: "A Place id, from resolve or search"},
            content: %Schema{type: :string, description: "Markdown"},
            visibility: Fields.visibility(),
            starts_at_local: Fields.local_time(),
            starts_tz: %Schema{type: :string, example: "America/Denver"},
            companion_uris: %Schema{
              type: :array,
              items: %Schema{type: :string},
              maxItems: 64,
              description: "URIs of people this site knows"
            },
            publish: %Schema{type: :boolean, default: false, description: "False saves a draft"}
          }
        }
      ]
    })
  end

  defmodule CheckinUpdate do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "CheckinUpdate",
      description: "Times change only for the site owner; visibility only on drafts.",
      allOf: [
        RevixWeb.ApiSchemas.References,
        %Schema{
          type: :object,
          properties: %{
            content: %Schema{type: :string},
            visibility: Fields.visibility(),
            starts_at_local: Fields.local_time(),
            starts_tz: %Schema{type: :string}
          }
        }
      ]
    })
  end

  defmodule PostCreate do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "PostCreate",
      description: "For the site owner; anyone else gets 403.",
      allOf: [
        RevixWeb.ApiSchemas.References,
        %Schema{
          type: :object,
          properties: %{
            name: %Schema{type: :string, description: "Title"},
            content: %Schema{type: :string, description: "Markdown"},
            visibility: Fields.visibility(),
            place_ids: %Schema{type: :array, items: %Schema{type: :string}, maxItems: 64},
            companion_uris: %Schema{type: :array, items: %Schema{type: :string}, maxItems: 64},
            published_tz: %Schema{type: :string, description: "Required to publish"},
            publish: %Schema{type: :boolean, default: false}
          }
        }
      ]
    })
  end

  defmodule PostUpdate do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "PostUpdate",
      allOf: [
        RevixWeb.ApiSchemas.References,
        %Schema{
          type: :object,
          properties: %{
            name: %Schema{type: :string},
            content: %Schema{type: :string},
            visibility: Fields.visibility()
          }
        }
      ]
    })
  end

  defmodule PostPublish do
    @moduledoc false
    OpenApiSpex.schema(%{
      title: "PostPublish",
      type: :object,
      required: [:published_tz],
      properties: %{published_tz: %Schema{type: :string, example: "Europe/Paris"}}
    })
  end
end
