defmodule PhoenixKitVisualBuilder.ComponentsTest do
  use ExUnit.Case, async: false

  alias PhoenixKitVisualBuilder.Components

  defmodule Quote do
    use PhoenixKitVisualBuilder.Component

    @impl true
    def type, do: "test.quote"
    @impl true
    def label, do: "Quote"
    @impl true
    def icon, do: "hero-chat-bubble-left"
    @impl true
    def parents, do: ["div"]
    @impl true
    def render(node, _children, ctx), do: ["<blockquote", ctx.attrs.(node), "></blockquote>"]
  end

  defmodule FakeHeading do
    use PhoenixKitVisualBuilder.Component

    @impl true
    def type, do: "heading"
    @impl true
    def label, do: "Fake"
    @impl true
    def icon, do: "x"
    @impl true
    def render(_node, _children, _ctx), do: []
  end

  setup do
    previous = Application.get_env(:phoenix_kit_visual_builder, :components)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:phoenix_kit_visual_builder, :components, previous),
        else: Application.delete_env(:phoenix_kit_visual_builder, :components)

      Components.reload()
    end)
  end

  test "built-ins are registered and placement rules hold" do
    assert Components.get("div") == PhoenixKitVisualBuilder.Components.Div
    assert Components.accepts?("div", "paragraph")
    assert Components.accepts?("root", "div")
    refute Components.accepts?("paragraph", "div")
    refute Components.accepts?("div", "root")
    assert Components.container?("div")
    refute Components.container?("heading")
  end

  test "configured components join; a duplicate type or a non-component is skipped" do
    Application.put_env(:phoenix_kit_visual_builder, :components, [Quote, FakeHeading, String])
    Components.reload()

    assert Components.get("test.quote") == Quote
    assert Components.get("heading") == PhoenixKitVisualBuilder.Components.Heading
    assert Components.accepts?("div", "test.quote")
    refute Components.accepts?("root", "test.quote")
  end

  test "the palette leaves out the root and groups by category" do
    palette = Components.palette("page")
    types = for {_cat, mods} <- palette, mod <- mods, do: mod.type()
    assert "div" in types and "heading" in types and "paragraph" in types
    refute "root" in types
    assert [{"Layout", _} | _] = palette
  end
end
