defmodule PhoenixKitVisualBuilder do
  @moduledoc """
  A visual builder for PhoenixKit: assemble pages from components on a
  live canvas, with full CSS Grid and Flexbox control per breakpoint, then
  publish them as pages or as the site's front page.

  ## Pieces

    * `PhoenixKitVisualBuilder.Tree` - the document tree and every edit as a
      pure function
    * `PhoenixKitVisualBuilder.Component` / `Components` - the component
      behaviour and registry (built-ins: Div, Heading, Paragraph; other
      packages contribute more)
    * `PhoenixKitVisualBuilder.Style` / `StyleSchema` / `Breakpoints` - CSS
      properties, their checks, and desktop-first breakpoints
    * `PhoenixKitVisualBuilder.Renderer` - HTML + CSS, shared by the canvas
      and the public page
    * `PhoenixKitVisualBuilder.Documents` - storage, draft/publish, the
      front page
    * `PhoenixKitVisualBuilder.Web.EditorLive` - the editor

  ## Host wiring

  Admin pages and `/pages/:slug` route themselves. To serve the front page
  from the builder, add the plug to the host's `:browser` pipeline (after
  any plug that assigns a CSP nonce):

      plug PhoenixKitVisualBuilder.Web.FrontPage

  It answers `GET /` with the published front page when one is set, and
  passes the request on otherwise.
  """

  use PhoenixKit.Module
  use Gettext, backend: PhoenixKitVisualBuilder.Gettext

  alias PhoenixKit.Dashboard.Tab
  alias PhoenixKit.Settings

  @version Mix.Project.config()[:version]

  @impl PhoenixKit.Module
  def module_key, do: "visual_builder"

  @impl PhoenixKit.Module
  def module_name, do: "Visual Builder"

  @impl PhoenixKit.Module
  def enabled? do
    Settings.get_boolean_setting("visual_builder_enabled", false)
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  @impl PhoenixKit.Module
  def enable_system do
    Settings.update_boolean_setting_with_module("visual_builder_enabled", true, module_key())
  end

  @impl PhoenixKit.Module
  def disable_system do
    Settings.update_boolean_setting_with_module("visual_builder_enabled", false, module_key())
  end

  @impl PhoenixKit.Module
  def version, do: @version

  @impl PhoenixKit.Module
  def permission_metadata do
    %{
      key: module_key(),
      label: "Visual Builder",
      icon: "hero-paint-brush",
      description: "Build pages visually and publish them",
      gettext_backend: PhoenixKitVisualBuilder.Gettext,
      gettext_domain: "default"
    }
  end

  @impl PhoenixKit.Module
  def admin_tabs do
    [
      %Tab{
        id: :admin_visual_builder,
        label: "Visual Builder",
        gettext_backend: PhoenixKitVisualBuilder.Gettext,
        gettext_domain: "default",
        icon: "hero-paint-brush",
        path: "visual-builder",
        priority: 650,
        level: :admin,
        permission: module_key(),
        match: :prefix,
        group: :admin_modules,
        live_view: {PhoenixKitVisualBuilder.Web.IndexLive, :index}
      },
      %Tab{
        id: :admin_visual_builder_edit,
        label: "Edit page",
        gettext_backend: PhoenixKitVisualBuilder.Gettext,
        gettext_domain: "default",
        path: "visual-builder/:uuid/edit",
        priority: 651,
        level: :admin,
        permission: module_key(),
        parent: :admin_visual_builder,
        visible: false,
        live_view: {PhoenixKitVisualBuilder.Web.EditorLive, :edit}
      }
    ]
  end

  @doc false
  @spec translatable_labels() :: [String.t()]
  def translatable_labels do
    [
      dgettext_noop("default", "Visual Builder"),
      dgettext_noop("default", "Edit page")
    ]
  end

  @impl PhoenixKit.Module
  def css_sources, do: [:phoenix_kit_visual_builder]

  @impl PhoenixKit.Module
  def js_sources do
    [
      %{
        app: :phoenix_kit_visual_builder,
        file: "static/assets/phoenix_kit_visual_builder.js",
        global: "PhoenixKitVisualBuilderHooks"
      }
    ]
  end

  @impl PhoenixKit.Module
  def route_module, do: PhoenixKitVisualBuilder.Routes

  @impl PhoenixKit.Module
  def migration_module, do: PhoenixKitVisualBuilder.Migrations

  @impl PhoenixKit.Module
  def reserved_route_prefixes, do: ["pages"]
end
