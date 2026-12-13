defmodule PhoenixKitVisualBuilder.Web.PageController do
  @moduledoc """
  Serves built documents as pages:

    * `show` - `/pages/:slug`, the published copy, while the module is on
    * `preview` - `/admin/visual-builder/:uuid/preview`, the draft, for an
      admin holding the module's permission (the route's pipeline already
      requires an admin)
  """

  use Phoenix.Controller, formats: [:html]

  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKitVisualBuilder.Documents
  alias PhoenixKitVisualBuilder.Web.NotFoundError
  alias PhoenixKitVisualBuilder.Web.PageHTML

  @doc false
  def show(conn, %{"slug" => slug}) do
    with true <- PhoenixKitVisualBuilder.enabled?(),
         %{} = doc <- Documents.get_published_by_slug(slug) do
      send_page(conn, doc.published, doc, preview: false)
    else
      _ -> raise NotFoundError
    end
  end

  @doc false
  def preview(conn, %{"uuid" => uuid}) do
    scope = conn.assigns[:phoenix_kit_current_scope]

    with true <- PhoenixKitVisualBuilder.enabled?(),
         true <- Scope.has_module_access?(scope, PhoenixKitVisualBuilder.module_key()),
         %{} = doc <- Documents.get_document(uuid) do
      send_page(conn, doc.draft, doc, preview: true)
    else
      _ -> raise NotFoundError
    end
  end

  @doc """
  Sends `tree` as a page. Shared with `PhoenixKitVisualBuilder.Web.FrontPage`.
  """
  @spec send_page(Plug.Conn.t(), map(), map(), keyword()) :: Plug.Conn.t()
  def send_page(conn, tree, doc, opts) do
    body =
      PageHTML.render(tree, doc.title,
        description: doc.description,
        nonce: PhoenixKitWeb.CSP.nonce(conn, :style),
        preview: Keyword.get(opts, :preview, false)
      )

    conn
    |> Plug.Conn.put_resp_content_type("text/html")
    |> Plug.Conn.send_resp(200, body)
  end
end
