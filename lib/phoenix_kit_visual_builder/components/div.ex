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

  @impl true
  def render(node, children, ctx) do
    tag = node["props"]["tag"]
    ["<", tag, ctx.attrs.(node), ">", children, "</", tag, ">"]
  end
end
