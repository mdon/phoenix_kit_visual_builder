defmodule PhoenixKitVisualBuilder.Test.Router do
  @moduledoc """
  Minimal router for the test suite, matching the URLs `PhoenixKitVisualBuilder.Paths`
  produces (no URL prefix, no locale segment on the single-language test DB).
  """

  use Phoenix.Router

  import Phoenix.LiveView.Router

  pipeline :browser do
    plug(:accepts, ["html"])
    plug(:fetch_session)
    plug(:fetch_live_flash)
    plug(:put_root_layout, {PhoenixKitVisualBuilder.Test.Layouts, :root})
    plug(:protect_from_forgery)
    plug(PhoenixKitVisualBuilder.Web.FrontPage)
    plug(:assign_test_scope)
  end

  scope "/admin/visual-builder", PhoenixKitVisualBuilder.Web do
    pipe_through(:browser)

    live_session :visual_builder_test,
      layout: {PhoenixKitVisualBuilder.Test.Layouts, :app},
      on_mount: {PhoenixKitVisualBuilder.Test.Hooks, :assign_scope} do
      live("/", IndexLive, :index)
      live("/:uuid/edit", EditorLive, :edit)
    end

    get("/:uuid/preview", PageController, :preview)
  end

  scope "/", PhoenixKitVisualBuilder.Web do
    pipe_through(:browser)
    get("/pages/:slug", PageController, :show)

    # A host shows the demo anywhere, logged in or not.
    live_session :visual_builder_demo do
      live("/demo", EditorLive, :demo)
    end
  end

  scope "/" do
    pipe_through(:browser)
    get("/", PhoenixKitVisualBuilder.Test.HomeController, :index)
  end

  # Production's `:phoenix_kit_admin_only` pipeline puts the scope on the
  # conn; the test reads it from the session the way the LiveView hook does.
  defp assign_test_scope(conn, _opts) do
    case Plug.Conn.get_session(conn, "phoenix_kit_test_scope") do
      nil -> conn
      scope -> Plug.Conn.assign(conn, :phoenix_kit_current_scope, scope)
    end
  end
end
