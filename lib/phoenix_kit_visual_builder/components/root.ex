defmodule PhoenixKitVisualBuilder.Components.Root do
  @moduledoc """
  The document itself: the one node every document starts from. It holds
  the page-wide styles (background, font, the outer layout) and cannot be
  inserted, moved or deleted.
  """

  use PhoenixKitVisualBuilder.Component

  @impl true
  def type, do: "root"
  @impl true
  def label, do: "Page"
  @impl true
  def icon, do: "hero-document"
  @impl true
  def children, do: :any
  @impl true
  def parents, do: []
  @impl true
  def insertable?, do: false

  @impl true
  def default_styles do
    %{
      "base" => %{
        "display" => "flex",
        "flex-direction" => "column",
        "min-height" => "100vh",
        "font-family" => "system-ui, sans-serif",
        "line-height" => "1.5",
        "color" => "#111827",
        "background-color" => "#ffffff"
      }
    }
  end

  @impl true
  def render(node, children, ctx) do
    ["<div", ctx.attrs.(node), ">", children, "</div>"]
  end
end
