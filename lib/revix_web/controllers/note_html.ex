defmodule RevixWeb.NoteHTML do
  use RevixWeb, :html

  alias RevixWeb.ConversationComponents
  alias RevixWeb.ConversationLive

  embed_templates "note_html/*"
end
