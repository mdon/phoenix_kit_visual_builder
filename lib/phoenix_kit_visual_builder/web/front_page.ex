defmodule PhoenixKitVisualBuilder.Web.FrontPage do
  @moduledoc """
  Serves the builder's front page at the site root.

  Add it to the host's `:browser` pipeline, after any plug that assigns a
  CSP nonce:

      plug PhoenixKitVisualBuilder.Web.FrontPage

  On `GET` / `HEAD` of `/` (or of the paths given with `paths: [...]`) it
  answers with the published front page and halts, while the module is on
  and a published front page is set. In every other case, and if anything
  goes wrong, it passes the request on untouched, so the host's own `/`
  keeps working.
  """

  @behaviour Plug

  require Logger

  alias PhoenixKitVisualBuilder.Documents
  alias PhoenixKitVisualBuilder.Web.PageController

  @impl Plug
  def init(opts), do: %{paths: Keyword.get(opts, :paths, ["/"])}

  @impl Plug
  def call(%Plug.Conn{method: method, request_path: path} = conn, %{paths: paths})
      when method in ["GET", "HEAD"] do
    if path in paths, do: serve(conn), else: conn
  end

  def call(conn, _opts), do: conn

  defp serve(conn) do
    with true <- PhoenixKitVisualBuilder.enabled?(),
         %{} = doc <- Documents.front_page() do
      conn
      |> PageController.send_page(doc.published, doc, preview: false)
      |> Plug.Conn.halt()
    else
      _ -> conn
    end
  rescue
    e ->
      Logger.error("[VisualBuilder] front page failed: " <> Exception.message(e))
      conn
  end
end
