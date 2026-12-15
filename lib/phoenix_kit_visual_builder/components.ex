defmodule PhoenixKitVisualBuilder.Components do
  @moduledoc """
  The component registry: which node types exist and which module renders
  each.

  Three sources, in this order:

    1. the built-ins (`Root`, `Div`, `Heading`, `Paragraph`);
    2. the host's `config :phoenix_kit_visual_builder, components: [Mod, ...]`;
    3. every loaded PhoenixKit module that exports
       `phoenix_kit_visual_builder_components/0` (a duck-typed function, the
       way dashboards discovers widgets), returning a list of component
       modules.

  A type id may be registered once: a later duplicate is skipped with a
  warning, so a contributed component cannot replace a built-in. Modules
  that do not implement the behaviour are skipped the same way.

  The registry is built on first use and kept in `:persistent_term`;
  `reload/0` rebuilds it (tests, or a host that registers components at
  runtime).
  """

  require Logger

  alias PhoenixKitVisualBuilder.Components.{Div, Heading, Paragraph, Root}

  @builtins [Root, Div, Heading, Paragraph]
  @key {__MODULE__, :registry}

  @doc "Every registered component module, in registration order."
  @spec all() :: [module()]
  def all, do: registry().modules

  @doc "The component module for `type`, or `nil`."
  @spec get(term()) :: module() | nil
  def get(type) when is_binary(type), do: Map.get(registry().by_type, type)
  def get(_type), do: nil

  @doc "The components the palette offers for documents of `kind`, grouped by category."
  @spec palette(String.t()) :: [{String.t(), [module()]}]
  def palette(kind) do
    all()
    |> Enum.filter(&(&1.insertable?() and allowed_in_kind?(&1, kind)))
    |> Enum.group_by(& &1.category())
    |> Enum.sort_by(fn {category, _} -> category_order(category) end)
  end

  @doc "Whether `mod` may appear in a document of `kind`."
  @spec allowed_in_kind?(module(), String.t()) :: boolean()
  def allowed_in_kind?(mod, kind) do
    case mod.kinds() do
      :all -> true
      kinds -> kind in kinds
    end
  end

  @doc """
  Whether a node of `child_type` may sit directly inside a node of
  `parent_type`: the parent's child policy and the child's parent list
  must both allow it.
  """
  @spec accepts?(String.t(), String.t()) :: boolean()
  def accepts?(parent_type, child_type) do
    with parent when not is_nil(parent) <- get(parent_type),
         child when not is_nil(child) <- get(child_type) do
      child_ok =
        case parent.children() do
          :none -> false
          :any -> true
          {:only, types} -> child_type in types
        end

      parent_ok =
        case child.parents() do
          :any -> true
          types -> parent_type in types
        end

      child_ok and parent_ok
    else
      _ -> false
    end
  end

  @doc """
  A component's extra menu items for `node`; `[]` when it has none or they
  are not a list of maps (a contributed component must not break the menu).
  """
  @spec menu_items(module(), map(), String.t()) :: [map()]
  def menu_items(mod, node, breakpoint) do
    if function_exported?(mod, :menu_items, 2) do
      case mod.menu_items(node, breakpoint) do
        items when is_list(items) -> Enum.filter(items, &is_map/1)
        _ -> []
      end
    else
      []
    end
  end

  @doc "Whether nodes of `type` take children at all."
  @spec container?(String.t()) :: boolean()
  def container?(type) do
    case get(type) do
      nil -> false
      mod -> mod.children() != :none
    end
  end

  @doc "Rebuilds the registry."
  @spec reload() :: :ok
  def reload do
    :persistent_term.put(@key, build())
    :ok
  end

  defp registry do
    case :persistent_term.get(@key, nil) do
      nil ->
        registry = build()
        :persistent_term.put(@key, registry)
        registry

      registry ->
        registry
    end
  end

  defp build do
    candidates =
      @builtins ++
        List.wrap(Application.get_env(:phoenix_kit_visual_builder, :components, [])) ++
        contributed()

    {modules, by_type} =
      Enum.reduce(candidates, {[], %{}}, fn mod, {mods, by_type} ->
        cond do
          not component?(mod) ->
            Logger.warning("[VisualBuilder] #{inspect(mod)} is not a builder component; skipped")
            {mods, by_type}

          Map.has_key?(by_type, mod.type()) ->
            warn_duplicate(mod, by_type[mod.type()])
            {mods, by_type}

          true ->
            {[mod | mods], Map.put(by_type, mod.type(), mod)}
        end
      end)

    %{modules: Enum.reverse(modules), by_type: by_type}
  end

  defp component?(mod) do
    behaviours =
      if is_atom(mod) and Code.ensure_loaded?(mod),
        do: mod.module_info(:attributes) |> Keyword.get_values(:behaviour) |> List.flatten(),
        else: []

    PhoenixKitVisualBuilder.Component in behaviours and function_exported?(mod, :render, 3) and
      function_exported?(mod, :type, 0)
  end

  defp warn_duplicate(same, same), do: :ok

  defp warn_duplicate(mod, registered) do
    Logger.warning(
      "[VisualBuilder] component type #{inspect(mod.type())} from #{inspect(mod)} is already registered by #{inspect(registered)}; skipped"
    )
  end

  defp contributed do
    PhoenixKit.ModuleRegistry.all_modules()
    |> Enum.filter(fn mod ->
      Code.ensure_loaded?(mod) and
        function_exported?(mod, :phoenix_kit_visual_builder_components, 0)
    end)
    |> Enum.flat_map(fn mod ->
      try do
        List.wrap(mod.phoenix_kit_visual_builder_components())
      rescue
        e ->
          Logger.warning(
            "[VisualBuilder] #{inspect(mod)}.phoenix_kit_visual_builder_components/0 raised: #{Exception.message(e)}"
          )

          []
      end
    end)
  rescue
    _ -> []
  catch
    :exit, _ -> []
  end

  defp category_order("Layout"), do: 0
  defp category_order("Text"), do: 1
  defp category_order("Basic"), do: 2
  defp category_order(_), do: 3
end
