defmodule PhoenixKitVisualBuilder.Components.Heading do
  @moduledoc "A heading, `h1` to `h6`. Plain text; a line break in it renders as `<br>`."

  use PhoenixKitVisualBuilder.Component

  @levels ~w(h1 h2 h3 h4 h5 h6)

  @impl true
  def type, do: "heading"
  @impl true
  def label, do: "Heading"
  @impl true
  def icon, do: "hero-h1"
  @impl true
  def category, do: "Text"
  @impl true
  def text_prop, do: "text"

  @impl true
  def default_props, do: %{"level" => "h2", "text" => "Heading"}

  @impl true
  def prop_fields do
    [
      %{key: "text", kind: :textarea, label: "Text"},
      %{
        key: "level",
        kind: :select,
        label: "Level",
        options: Enum.map(@levels, &{String.upcase(&1), &1})
      }
    ]
  end

  @impl true
  def render(node, _children, ctx) do
    tag = node["props"]["level"]
    ["<", tag, ctx.attrs.(node), ">", ctx.text.(node["props"]["text"]), "</", tag, ">"]
  end
end
