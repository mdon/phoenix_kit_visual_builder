defmodule PhoenixKitVisualBuilder.Routes do
  @moduledoc """
  The module's non-LiveView routes, spliced into the host router by core
  (`generate/1` runs early, before the localized catch-alls):

    * `GET /pages/:slug` - a published document as a page
    * `GET /admin/visual-builder/:uuid/preview` - the draft, full page, for
      admins with the module's permission

  Both come in a bare and a `/:locale` shape. The paths are literal (no
  catch-all), so they cannot capture an admin URL. The admin LiveViews are
  routed by their tabs in `admin_tabs/0`.

  The front page is not routed here: the host keeps `/` and adds
  `PhoenixKitVisualBuilder.Web.FrontPage` to its pipeline (see the README).
  """

  @doc false
  def generate(url_prefix) do
    quote do
      scope unquote(localized_scope(url_prefix)) do
        pipe_through([:browser, :phoenix_kit_auto_setup, :phoenix_kit_locale_validation])
        unquote(public_routes_block(:localized))
      end

      scope unquote(url_prefix) do
        pipe_through([:browser, :phoenix_kit_auto_setup])
        unquote(public_routes_block(:bare))
      end

      scope unquote(localized_scope(url_prefix)) do
        pipe_through([
          :browser,
          :phoenix_kit_auto_setup,
          :phoenix_kit_locale_validation,
          :phoenix_kit_admin_only
        ])

        unquote(preview_routes_block(:localized))
      end

      scope unquote(url_prefix) do
        pipe_through([:browser, :phoenix_kit_auto_setup, :phoenix_kit_admin_only])
        unquote(preview_routes_block(:bare))
      end
    end
  end

  @doc false
  def public_routes(_url_prefix), do: nil

  defp localized_scope(prefix) when prefix in ["/", ""], do: "/:locale"
  defp localized_scope(prefix), do: "#{prefix}/:locale"

  defp public_routes_block(shape) do
    as = if shape == :localized, do: :visual_builder_page_localized, else: :visual_builder_page

    quote do
      get("/pages/:slug", PhoenixKitVisualBuilder.Web.PageController, :show, as: unquote(as))
    end
  end

  defp preview_routes_block(shape) do
    as =
      if shape == :localized,
        do: :visual_builder_preview_localized,
        else: :visual_builder_preview

    quote do
      get(
        "/admin/visual-builder/:uuid/preview",
        PhoenixKitVisualBuilder.Web.PageController,
        :preview,
        as: unquote(as)
      )
    end
  end
end
