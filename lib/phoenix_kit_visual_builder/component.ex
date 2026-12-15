defmodule PhoenixKitVisualBuilder.Component do
  @moduledoc """
  The behaviour every builder component implements.

  A component is one kind of node: what the palette offers, what the
  inspector's Content tab edits, which children it takes and how it renders.
  `use PhoenixKitVisualBuilder.Component` supplies a default for every
  optional callback.

      defmodule MyApp.Builder.Quote do
        use PhoenixKitVisualBuilder.Component

        @impl true
        def type, do: "my_app.quote"
        @impl true
        def label, do: "Quote"
        @impl true
        def icon, do: "hero-chat-bubble-bottom-center-text"
        @impl true
        def default_props, do: %{"text" => "Quote"}
        @impl true
        def prop_fields, do: [%{key: "text", kind: :textarea, label: "Text"}]
        @impl true
        def text_prop, do: "text"
        @impl true
        def render(node, _children, ctx) do
          ["<blockquote", ctx.attrs.(node), ">", ctx.text.(node["props"]["text"]), "</blockquote>"]
        end
      end

  Register it with `config :phoenix_kit_visual_builder, components: [MyApp.Builder.Quote]`,
  or from another PhoenixKit module with a `phoenix_kit_visual_builder_components/0`
  function returning the list (see `PhoenixKitVisualBuilder.Components`).

  ## Rendering

  `render/3` gets the node (props already cleaned by `cast_props/1`), the
  rendered children as iodata, and a context map:

    * `:target` - `:page` (the public page) or `:editor` (the canvas)
    * `:attrs` - a function returning the node's identifying attributes
      (`class`, and in the editor `data-vb-*`); every element a component
      renders as the node itself must carry them, or its styles do not apply
      and the editor cannot select it
    * `:escape` - HTML-escapes a text value
    * `:text` - HTML-escapes plain text and turns line breaks into `<br>`

  Everything a component writes that came from a prop must go through
  `ctx.escape`. Text props hold plain text, never HTML.
  """

  @typedoc "A field of the inspector's Content tab."
  @type field :: %{
          required(:key) => String.t(),
          required(:kind) => :text | :textarea | :select,
          required(:label) => String.t(),
          optional(:options) => [{String.t(), String.t()}]
        }

  @typedoc """
  Which children a component takes: `:none`, `:any`, or only the listed types.
  """
  @type child_policy :: :none | :any | {:only, [String.t()]}

  @doc "The stable type id stored in documents. Contributed components namespace it (`\"my_app.quote\"`)."
  @callback type() :: String.t()

  @doc "The name shown in the palette, the layers tree and the inspector."
  @callback label() :: String.t()

  @doc "A Heroicon name (`\"hero-…\"`)."
  @callback icon() :: String.t()

  @doc "The palette section it is listed under."
  @callback category() :: String.t()

  @doc "Which children it accepts."
  @callback children() :: child_policy()

  @doc "Which parents it may be placed in: `:any` or a list of types."
  @callback parents() :: :any | [String.t()]

  @doc ~s|Document kinds ("page", "email", "fragment") it may appear in: `:all` or a list.|
  @callback kinds() :: :all | [String.t()]

  @doc "Props of a freshly inserted node."
  @callback default_props() :: map()

  @doc "Styles of a freshly inserted node, per breakpoint."
  @callback default_styles() :: map()

  @doc "The fields of the inspector's Content tab."
  @callback prop_fields() :: [field()]

  @doc """
  Cleans props read from a document or sent by the editor: unknown keys
  dropped, values coerced, defaults filled in. Must accept any map.
  """
  @callback cast_props(map()) :: map()

  @doc "The prop edited inline on the canvas by double-click, or `nil`."
  @callback text_prop() :: String.t() | nil

  @doc "Whether the palette offers it (the document root does not)."
  @callback insertable?() :: boolean()

  @doc """
  Extra right-click menu items for `node` while `breakpoint` is being
  edited, shown before the items every element has. Items are maps as
  described in `PhoenixKitVisualBuilder.ContextMenu`; their actions are the
  menu's own (`"style"`, `"prop"`, `"insert"`, …), so a component cannot
  add an operation the editor does not already check. Every `:select`
  prop field already gets a submenu without this.
  """
  @callback menu_items(node :: map(), breakpoint :: String.t()) :: [map()]

  @doc "Renders the node."
  @callback render(node :: map(), children :: iodata(), ctx :: map()) :: iodata()

  defmacro __using__(_opts) do
    quote do
      @behaviour PhoenixKitVisualBuilder.Component

      @impl true
      def category, do: "Basic"
      @impl true
      def children, do: :none
      @impl true
      def parents, do: :any
      @impl true
      def kinds, do: :all
      @impl true
      def default_props, do: %{}
      @impl true
      def default_styles, do: %{}
      @impl true
      def prop_fields, do: []
      @impl true
      def text_prop, do: nil
      @impl true
      def insertable?, do: true
      @impl true
      def menu_items(_node, _breakpoint), do: []

      @impl true
      def cast_props(props) when is_map(props) do
        PhoenixKitVisualBuilder.Component.cast_fields(props, prop_fields(), default_props())
      end

      def cast_props(_props), do: default_props()

      defoverridable category: 0,
                     children: 0,
                     parents: 0,
                     kinds: 0,
                     default_props: 0,
                     default_styles: 0,
                     prop_fields: 0,
                     text_prop: 0,
                     insertable?: 0,
                     menu_items: 2,
                     cast_props: 1
    end
  end

  @max_text 20_000

  @doc """
  The default `cast_props/1`: keeps the declared fields, as strings; a
  `:select` value outside its options falls back to the default; text is
  capped at #{@max_text} characters and has `\\r\\n` normalised to `\\n`.
  """
  @spec cast_fields(map(), [field()], map()) :: map()
  def cast_fields(props, fields, defaults) do
    Enum.reduce(fields, defaults, fn field, acc ->
      case cast_field(field, Map.get(props, field.key)) do
        {:ok, value} -> Map.put(acc, field.key, value)
        :error -> acc
      end
    end)
  end

  defp cast_field(%{kind: :select, options: options}, value) when is_binary(value) do
    if Enum.any?(options, fn {_label, v} -> v == value end), do: {:ok, value}, else: :error
  end

  defp cast_field(%{kind: kind}, value) when kind in [:text, :textarea] and is_binary(value) do
    # Trailing line breaks are dropped: they render as nothing, and the
    # canvas's inline editor cannot keep them either.
    {:ok,
     value
     |> String.replace("\r\n", "\n")
     |> String.slice(0, @max_text)
     |> String.trim_trailing("\n")}
  end

  defp cast_field(_field, _value), do: :error
end
