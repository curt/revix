# CLAUDE.md

Read `AGENTS.md` too: general Phoenix/Elixir/Ecto/HTML guidelines.

## Commands

- `make tests`: tests plus coverage reports (`cover/excoveralls.html`, `.json`)
- `make coveralls-push`: posts `cover/excoveralls.json` to coveralls.io for `HEAD`; needs `COVERALLS_REPO_TOKEN` and a clean tree. Run `make tests` first
- `make precommit`: format, `compile --warnings-as-errors`, `credo --strict`, `deps.unlock --unused`, then `make tests`
- `make coverage`: coverage report only
- `make serve`, `make create-db`, `make migrate-db`, `make rollback-db`
- `make credo`: `mix credo --strict`; CI fails on any issue. `mix credo explain file.ex:LINE` explains one
- JS: `cd assets && npm test` (vitest, jsdom)
- `make browser-tests`: installs Playwright browsers, builds assets, runs `mix test --only playwright`
- `make mutate TESTS="test/revix/foo_test.exs" ARGS="--since main"`: Mutare on changed lines, uncommitted ones included. Without `TESTS` it first runs the whole suite (~4 min). Always scope with `--since`, `--only` or `--line`: mutating all of `lib/` at once doesn't compile. One run at a time across worktrees; they share `revix_test1`–`4`
- `make mutate-js ARGS="--mutate js/foo.js:10-40"`: StrykerJS; paths are relative to `assets/`. Not while `make mutate` runs: Mutare copies its temp files and crashes

`tests`, `precommit` and `coverage` run the same instrumented suite: run one per session. Use `make`, not `mix test`/`mix precommit`, so `.env` loads; `mix test path/to_test.exs` is fine for targeted runs.

## Git

Remote names and base branches vary by clone; check `git remote -v` and `git branch -vv` before pushing, and target the branch the work was cut from. Conventional Commits without a scope (`feat:`, `fix:`, `chore:`, `docs:`, `test:`).

Merging another developer's PR: add a one-line feature summary with the PR link under their name in `CONTRIBUTORS.md`.

## Coverage and testing

- ExCoveralls, reported to coveralls.io from CI. Target 90% overall, no module below 50%; new modules ≥90%. Exclusions in `coveralls.json` (includes `lib/revix_web/maintenance/`).
- Newly uncovered guard, catch-all, or `{:error, _}` clauses are untested behavior: add a minimal fixture that hits them. Ignore pre-existing gaps.
- Inject collaborators so tests can swap them. Domain modules (`lib/revix/`) never call `RevixWeb.*` (`Endpoint`, `CanonicalRoutes`): take `uri_fn`/`url_fn` callbacks or app-config plugs.

### Req.Test (HTTP stubs)

`Revix.Overpass` is the model: the module reads `Application.get_env(:revix, :overpass_req_plug)` and passes it as `:plug`; `config/test.exs` sets `{Req.Test, :overpass}`. Stub with `Req.Test.stub/2`; for a LiveView's tasks, `Req.Test.allow(:overpass, self(), view.pid)`. Simulate failures with `Req.Test.transport_error/2`, never by raising. Such tests are `async: false`; never `set_req_test_to_shared()`.

### Browser tests

For regressions only a real browser shows: focus, visibility, socket drops, hooks. `use RevixWeb.BrowserCase` (`PhoenixTest.Playwright`); its `:playwright` tag keeps them out of `make tests` and coverage. Parameterize over `:chromium` and `:webkit` pools. Requests to other sites (`https://`) get a blank image. Helpers: `sign_in/2`, `assert_live_connected/1`, `switch_tab_and_back/1`, `hide_and_show/1`, `drop_and_restore_socket/1`; raw Playwright via `unwrap/2` and `PlaywrightEx`. LiveViews share the sandbox through `RevixWeb.Live.Sandbox`, first in every `live_session`. Failures: `PW_SCREENSHOT=true` or `PW_TRACE=true`, output in `tmp/`.

### LiveView sandbox disconnects

`Postgrex.Protocol disconnected ... exited` means sandbox cleanup killed a LiveView mid-query. For `live_isolated`, allow the LV pid on the sandbox and register an `on_exit` that kills and awaits it (see `mount_conversation` in `test/revix_web/live/conversation_live_test.exs`). After events that broadcast, call `render(lv)` to flush pending `handle_info` work.

## Project structure

Phoenix 1.8, `phx.gen.auth`, built for ActivityPub federation. Each context's moduledoc owns its details; non-obvious rules:

- **Entries**: checkins and posts. Remote entries reach lists only for signed-in followers of their author (`Entries.Query.visible_to/2`) and are never re-served as ActivityPub. A local entry's `content_html` holds inline photo markers: show it through `Entries.InlineImages`, never `raw/1` alone.
- **Remote fetch** (`Federation.RemoteEntries.fetch_entry/2`): imports via `Entries.Inbound`, shared with the inbox. Fetched rows get `fetched_at`; `Entries.Fetched.purge_unused/2` deletes unused ones after 7 days.
- **Likes**: soft delete via `unliked_at` (nil = active). Likes, companions and comments are written only through LiveViews and the app API (`Revix.AppEntries`, `Revix.AppReplies`, `ApiV1.LikeController`), except comments imported by `Revix.Imports`.
- **EntryPeople**: companions; hard delete.
- **Check-in counts**: `Entries.CheckinStats.for_person/2`, limited to what its `:scope` may see.
- **Optional email**: carries `Mailer.Unsubscribe` headers and footer line; links come from `URLs.unsubscribe_url/2`. A digest schedule of `:none` silences every kind. Never change `UnsubscribeToken`'s salt.
- **Media**: Waffle + S3; orphans removed when the last entry detaches.
- **Tags**: author-scoped; slug and `hashtag` unique per author. Only the author edits; edits re-deliver tagged published entries.
- **Blocks**: `:user` matches one actor URI, `:domain` a host and subdomains. Enforced in `InboxController` (before key fetch), `Federation.Actors`, `Workers.BlockedActorGuard`, and `Follows.get_deliverable_followers/1`.
- **Imports**: `Revix.Imports` never broadcasts, delivers or notifies. API auth via owner-only `Revix.ApiTokens`; client is the `revix-import` repo.
- **Traces**: the `gpx_trace` library parses, normalizes and writes GPX. `traces_output_test.exs` pins what is stored; never regenerate its files. Only the author edits (`Traces.can_edit?/2`).

## Conventions

- **IDs**: 11-char Base58, at most `jpXCZedGfVQ` (2^64 - 1); not UUIDs. `Revix.Ecto.Base58Id` wraps the `ecto_base58` library.
- **Migrations**: `:text` strings, `:char, size: 11` ids. No FKs on URI references; id-keyed local join tables (`entry_traces`, `entry_tags`, `trace_tags`) use `on_delete: :delete_all`.
- **Enum-like Ecto types**: `use Revix.Ecto.Enum, values: [...]` (atom ↔ string).
- **Datetimes**: user-facing ones are three fields, `*_utc`, `*_local`, `*_tz` (from the browser's `Intl.DateTimeFormat`). Internal timestamps are UTC only.
- **References**: `author_uri`, `place_uri`, `entry_uri`, `in_reply_to_uri` hold canonical URLs, not FKs.
- **Moduledocs**: every module states what it owns in a sentence or two. Needing "and" for unrelated jobs means split the module. Update when responsibility changes.
- **Branching**: prefer multi-clause private functions over nested `case`/`if`. Drop no-op `with ... else {:error, r} -> {:error, r}`.
- **Large collections** (trackpoints, uploads, full tables): chain `Stream`, finish with one `Enum`; never `acc ++ list` in a loop.
- **Contexts**: list functions return bare lists; fallible ones `{:ok, _} | {:error, atom}`. Opts are keyword lists read with `Keyword.get/3`. Use a private `*_ok_or_not_found/1` helper.
- **Site menu**: entries live in `RevixWeb.Menu`, not the layout; hiding one is not authorization.
- **README**: update it for substantial features, same style, ≤20% word growth.
- No `@spec` typespecs.

## Localization

English is unprefixed, French is `/fr/...`; the path alone sets the locale (`Plugs.PutLocale`). Only `GET /` redirects by cookie or `Accept-Language` (`Plugs.EntryLocale`). Routes come from Routex (`RoutexBackend`); browser scopes sit in `preprocess_using`, feeds, federation and APIs outside.

- **Paths**: `~p` follows the locale; `~o` is Phoenix's. `*_path` helpers come from `LocalizedPaths`; `localized_url/1` localizes a stored local URL for an `href`. Stored and federated URIs use `CanonicalRoutes`. `PersonAuth`, `Live.PersonAuth` and `ControllerHelpers` wrap `~p` in `Locale.localize_path/1` (the router imports them).
- **LiveViews**: `live_session`s pass the locale via `Live.Locale.session/1`. A `live_render` child needs `on_mount RevixWeb.Live.Locale` and `Live.Locale.session(conn)` in its session.
- **Text**: wrap it in `gettext`/`ngettext` with `%{name}` bindings, never concatenation; markup inside a sentence goes in `<.sentence>` parts, and titles use `page_title/2`. Feeds, emails and ActivityPub stay English. Scripts use `t()` from `assets/js/i18n.js`; add keys to `RevixWeb.JSTranslations`. Then `mix gettext.extract --merge` and translate the new `fr` entries.
- **Tests**: components rendered outside a request need `Locale.put("en")` in setup (`ConnCase` does it).

## Oban

Cron workers live in `lib/revix/workers/`, registered in `config/config.exs`. New remote-person activity types need a subquery on `parent_as(:person).uri` in `activity_checks/0` (`lib/revix/people/remote_actors.ex`), plus a case in `test/revix/workers/purge_inactive_remote_people_worker_test.exs`.

## Auth and security

- Magic-link sessions. Roles `:user`, `:owner` (`People.set_person_role/2`). Plugs in `RevixWeb.PersonAuth`.
- Signed-out `current_scope` is `nil` everywhere; a `%Scope{}` always has a person. Match `%Scope{}` or use `Scope.owner?/1`, never `scope && scope.person`. `live_render/3` children use `RevixWeb.Live.PersonAuth.scope_from_session/1`.
- Entry auth: compare `entry.author_uri` with `scope.person.uri`.
- Validate uploads by magic bytes, not extension.
- Never pass raw `params` to changesets; extract permitted keys.
- `Person.private_key` is encrypted (`Revix.Ecto.EncryptedBinary`, `Revix.Vault`, `CLOAK_KEY`) and still needs `redact: true`. Data migrations call `Cloak.Ciphers.AES.GCM.encrypt/2` directly, not the vault.

## JavaScript tests

- Async click handlers need `.catch()`; await their effects with `vi.waitFor()`.
- Count chips with `.children.length`; remove them via `btn.parentElement`, not `.closest()`.
- Hooks are factory functions in their own modules (`place_search.js`); test by setting `el` and a `vi.fn()` `pushEvent`, then calling `mounted()`/`updated()`.
- Mock constructors like `Intl.DateTimeFormat` with `vi.spyOn`; `vi.restoreAllMocks()` in `afterEach`.
- Fixed time: `vi.useFakeTimers()` then `vi.setSystemTime(new Date(2026, 4, 8, 14, 5))`, never an ISO-Z string.
- In `mounted()`, shared setup (e.g. `pushEvent("set_defaults")`) goes before any early return.
- Multi-line JSDoc only on exported functions with non-obvious behavior; `//` elsewhere.
