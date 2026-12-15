defmodule PhoenixKitVisualBuilder.Components.Div do
  @moduledoc """
  A container: the building block of every layout. It takes any children
  and is where Flexbox and Grid are set up. The tag is a choice so a page
  can carry real landmarks (`section`, `header`, `nav`, …) without a
  separate component for each.
  """

  use PhoenixKitVisualBuilder.Component

  @tags ~w(div section header footer main article aside nav)

  @impl true
  def type, do: "div"
  @impl true
  def label, do: "Div"
  @impl true
  def icon, do: "hero-square-3-stack-3d"
  @impl true
  def category, do: "Layout"
  @impl true
  def children, do: :any

  @impl true
  def default_props, do: %{"tag" => "div"}

  @impl true
  def default_styles do
    %{
      "base" => %{
        "display" => "flex",
        "flex-direction" => "column",
        "gap" => "16px",
        "padding" => "16px"
      }
    }
  end

  @impl true
  def prop_fields do
    [%{key: "tag", kind: :select, label: "HTML tag", options: Enum.map(@tags, &{&1, &1})}]
  end

  @layouts [
    {"Stack", %{"display" => "flex", "flex-direction" => "column"}},
    {"Row", %{"display" => "flex", "flex-direction" => "row", "flex-wrap" => "nowrap"}},
    {"Row, wrapping", %{"display" => "flex", "flex-direction" => "row", "flex-wrap" => "wrap"}},
    {"Grid · 2 columns",
     %{"display" => "grid", "grid-template-columns" => "repeat(2, minmax(0, 1fr))"}},
    {"Grid · 3 columns",
     %{"display" => "grid", "grid-template-columns" => "repeat(3, minmax(0, 1fr))"}},
    {"Grid · 4 columns",
     %{"display" => "grid", "grid-template-columns" => "repeat(4, minmax(0, 1fr))"}},
    {"Block", %{"display" => "block"}}
  ]

  @gaps ~w(0 4px 8px 16px 24px 32px 48px)

  @impl true
  def menu_items(node, breakpoint) do
    alias PhoenixKitVisualBuilder.{ContextMenu, Style}

    effective = Style.effective(node["styles"] || %{}, breakpoint)

    layouts =
      for {label, set} <- @layouts do
        # Switching layout clears what the other layouts set, so "Row" on a
        # grid does not keep its columns.
        clear = Map.new(~w(flex-direction flex-wrap grid-template-columns), &{&1, ""})

        ContextMenu.item(label, "style", %{"set" => Map.merge(clear, set)},
          checked: Enum.all?(set, fn {k, v} -> effective[k] == v end)
        )
      end

    centre =
      ContextMenu.item(
        "Centre content",
        "style",
        %{"set" => %{"justify-content" => "center", "align-items" => "center"}},
        checked: effective["justify-content"] == "center" and effective["align-items"] == "center"
      )

    gap =
      if effective["display"] in ~w(flex grid inline-flex inline-grid) do
        [
          ContextMenu.submenu(
            "Gap",
            Enum.map(@gaps, fn v ->
              ContextMenu.item(v, "style", %{"set" => %{"gap" => v}},
                checked: effective["gap"] == v
              )
            end),
            hint: effective["gap"]
          )
        ]
      else
        []
      end

    [ContextMenu.submenu("Layout", layouts ++ [ContextMenu.sep(), centre]) | gap]
  end

  @impl true
  def render(node, children, ctx) do
    tag = node["props"]["tag"]
    ["<", tag, ctx.attrs.(node), ">", children, "</", tag, ">"]
  end
end
