defmodule PhoenixKitVisualBuilder.Components.Paragraph do
  @moduledoc "A paragraph of plain text; a line break in it renders as `<br>`."

  use PhoenixKitVisualBuilder.Component

  @impl true
  def type, do: "paragraph"
  @impl true
  def label, do: "Paragraph"
  @impl true
  def icon, do: "hero-bars-3-bottom-left"
  @impl true
  def category, do: "Text"
  @impl true
  def text_prop, do: "text"

  @impl true
  def default_props do
    %{"text" => "Write something here. Double-click to edit this text on the canvas."}
  end

  @impl true
  def prop_fields, do: [%{key: "text", kind: :textarea, label: "Text"}]

  @impl true
  def render(node, _children, ctx) do
    ["<p", ctx.attrs.(node), ">", ctx.text.(node["props"]["text"]), "</p>"]
  end
end
