# Revix

[![CI](https://github.com/curt/revix/actions/workflows/ci.yml/badge.svg)](https://github.com/curt/revix/actions/workflows/ci.yml)
[![Coverage Status](https://coveralls.io/repos/github/curt/revix/badge.svg)](https://coveralls.io/github/curt/revix)

A personal location journal with ActivityPub federation. Check in to places, write posts, tag companions, leave notes, follow other actors, and like entries. Built with Elixir/Phoenix.

## Features

- **Check-ins and notes** — record visits to places with optional notes and companions
- **Posts** — standalone entries not tied to a place, for freeform writing
- **Inline photos** — copy a saved photo's inline link from the editor and paste it on its own line in the Markdown; the photo shows there, with its caption, instead of after the text. Feeds drop it from their enclosures; ActivityPub still lists it as an attachment
- **Visibility** — each check-in or post is public, instance (anyone signed in here), followers, or private; drafts can change it, published entries keep it. Non-public entries leave lists, feeds, the sitemap, and tag and trace pages for those who may not see them; instance and private ones never federate, and followers ones go to followers without Public. Replies follow their conversation's entry
- **Drafts** — save check-ins and posts as drafts before publishing; the editor's View button saves a draft before opening it, and waits for unsaved edits to be saved on published entries. Entry, place, and trace forms warn before you leave with unsaved changes
- **Places** — backed by a local PostGIS database with live search via the OpenStreetMap Overpass API; results lead with a place's English (or `int_name`) name when it differs from the local one (language configurable). A place created from, or synced with, an OpenStreetMap element takes its postal address and its country, city, and US state from it
- **Traces** — upload GPX recordings; each is thinned, its stops detected, and any stretch of more than five minutes without fixes marked as a recording gap, and the normalized GPX is served from media storage, never stored point by point. Link start, stop, and end waypoints to existing or OpenStreetMap places, then attach traces to posts. Traces appear on their post and place maps, and a slider on each trace's page follows it with time, elevation, and distance (contributors and owners upload). A trace's author can reprocess its original GPX to pick up newer processing, keeping waypoint names and place links
- **Tags** — contributors and owners tag their own check-ins, posts, and traces with tags of their own, so authors never share a tag. Each tag has a page with a map of its places and waypoints, its published entries, traces, and places, links to other people's matching tags, here or on other servers, and its own Atom and RSS feeds. Only a tag's author can rename it, change its slug, or delete it; deleting a tag keeps its entries
- **Activity feeds** — site-wide Atom 1.0 and RSS 2.0 feeds of public check-ins, posts, and likes, plus a per-person Atom and RSS feed linked from every profile
- **Sitemap** — XML sitemap of public places, posts, profiles, traces, and tags
- **Likes and replies** — like any check-in or reply; replies show as one flat conversation, written in a dialog with up to four photos the author can remove or add to when editing, and every reply has its own page
- **Companions** — tag other users who were present at a check-in
- **Follows** — follow remote ActivityPub actors by URI
- **Pings** — peer-to-peer ActivityPub ping/pong between instances (owner-only)
- **Email notifications** — hourly, daily (default), weekly, or monthly digests of new posts, replies, likes, and companion tags on threads you follow, with one-click unsubscribe
- **Magic-link auth** — passwordless sign-in via email; the email also carries a six-digit code for signing in where the link can't open, such as an app's sign-in sheet or another device. Signup checks a proof of work (ALTCHA), a honeypot field and the email domain's MX records before sending
- **App sign-in** — native apps sign in with OAuth 2.0 (authorization code with PKCE S256, `revix://oauth/callback`), discovered at `/.well-known/oauth-authorization-server`. Access tokens last an hour; refresh tokens last 60 days from their last use and rotate on each refresh, and replaying a replaced one signs the app out. Settings, Apps lists signed-in apps and signs them out; changing your password signs out all of them
- **People** — the owner lists local people under Admin, makes them users, contributors, or owners, and confirms unverified emails; remote people are searchable there too
- **Languages** — the interface is in English and French. The language is in the path (`/fr/places` is French; unprefixed pages are English), so caches key on the URL alone. A menu switches languages and remembers the choice, and the home page follows that choice or the browser's languages. Content and federated URIs aren't translated
- **App API** — with an app access token, `/api/v1` finds nearby places (local and OpenStreetMap), uploads photos, and saves check-ins and posts as drafts or published, with photos, tags, and companions; drafts can be edited and published later. Creating posts is for the owner, as on the web. It also reads a timeline of what you and the people you follow published, and any entry you may see with its replies and likes, and you can like and reply; an `Idempotency-Key` header makes retrying a check-in, post or reply safe. Reads need the `read` scope, writes `write`. The OpenAPI spec at `/api/v1/openapi.json` declares every operation, so app clients are generated from it. Requests are rate limited per sign-in, nearby searches, replies and photo uploads more tightly. Photos never attached are deleted after a day; at most 100 may wait
- **Importing** — the owner creates expiring, revocable API tokens under Settings; with one, `PUT /api/import/{places,images,people,entries}/:id` brings in content from another system under ids it chooses, keeping original dates and tags. Imported entries can appear in the public feeds; imported comments become notes in their thread, by local people the import creates (confirmed, digests off unless a schedule is given) or finds by email. Imports send no federation deliveries or notifications. Re-sending an object skips it unless `?overwrite=true`; people are never overwritten. The [revix-import](https://github.com/curt/revix-import) tool uses this to move Klaxon posts, check-ins, places, photos, and email subscribers (keeping their digest schedules), and WordPress posts and comments

## Federation

Revix speaks ActivityPub: per-person RSA keypairs, HTTP Signatures, WebFinger discovery, NodeInfo, and JSON-LD responses for check-ins and places. NodeInfo advertises the Atom 1.0 and RSS 2.0 outbound feeds. Implemented activities: Follow/Accept/Undo (follows), Create/Update/Delete (entries, inbound and outbound), Like/Undo (inbound and outbound), and Ping/Pong. Inbound follows are auto-accepted by default. The owner can block a remote person, or a domain and its subdomains, from a list under Settings or from any remote reply or liker; activity from blocked actors is silently dropped, nothing more is delivered to them, and stored content from them can optionally be deleted. The owner can also fetch a public remote note or check-in by pasting its address; it's saved with its author and the likes its server lists, opened on a local page, kept out of activity lists unless the viewer follows the author, and removed after a week if nobody here interacts with it. Fetching it again, from the same form or its page, updates the saved copy. Local entries are fanned out to followers on create, update, and delete; edits to entries published more than 30 days ago (`UPDATE_PUSH_MAX_AGE_DAYS`) stay local, without Updates or companion notifications, and other servers see them on refetch. Likes and unlikes of local entries go to the entry author's followers. Tags travel as hashtags linking to their tag pages; linked hashtags on incoming notes become their author's tags. Pages include structured data (Schema.org JSON-LD) and microformats2 markup.

## Tech Stack

- **Elixir / Phoenix 1.8** with LiveView for the check-in flow
- **PostgreSQL + PostGIS** for location data
- **Tailwind CSS v4**
- **Waffle + S3** for avatar and image uploads
- **cloak_ecto** for AES-256-GCM encryption of private keys at rest

## Development

Requires Elixir, PostgreSQL with PostGIS, and a `.env` file. Copy `.env.example` if present, or set the variables listed in `config/runtime.exs`.

```sh
mix setup          # install deps, create and migrate DB, build assets
make serve         # start the server
make tests         # run the test suite
make browser-tests # run browser tests (Playwright: Chromium, WebKit)
make precommit     # compile, format, and test (run before committing)
```

Database operations:

```sh
make migrate-db
make rollback-db
```

After registering the first account, promote it to owner manually via `iex`; later roles change under Admin → People:

```elixir
Revix.People.set_person_role(Revix.Repo.get_by!(Revix.People.Person, email: "you@example.com"), :owner)
```

## Deployment

See [DEPLOYMENT.md](DEPLOYMENT.md) for Docker-based production setup, required environment variables, and reverse proxy notes. AWS (S3 for media and backups; SES for email, or any SMTP relay via the `SMTP_*` variables) is required in production; local development uses local storage and the test mail adapter.

## Contributors

See [CONTRIBUTORS.md](CONTRIBUTORS.md).

## License

Copyright &copy; 2026 Curt Gilman

This program is free software: you can redistribute it and/or modify it under the terms of the GNU Affero General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the [GNU Affero General Public License](LICENSE.txt) for more details.
