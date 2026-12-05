defmodule RevixWeb.TagHTML do
  use RevixWeb, :html

  import RevixWeb.TagPage, only: [tag_page: 1]

  embed_templates "tag_html/*"
end
