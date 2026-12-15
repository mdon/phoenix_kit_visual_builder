defmodule PhoenixKitVisualBuilder.Tree do
  @moduledoc """
  The document tree and every operation on it, as pure functions.

  A document is `%{"schema" => 1, "vars" => %{name => value}, "root" => node}`
  (`vars` are the document's CSS variables, rendered as `--vb-<name>`) and
  a node is

      %{
        "id" => "k3m9x2qpaz",
        "type" => "div",
        "props" => %{"tag" => "section"},
        "styles" => %{"base" => %{"display" => "grid"}, "mobile" => %{...}},
        "classes" => [],
        "children" => [node, ...]
      }

  `classes` is reserved for shared selectors (Oxygen's "classes"): kept
  through every operation, not yet rendered or edited.

  Every operation validates what it is asked against the component
  registry (a heading cannot take children, the root cannot move, a node
  cannot move into itself) and returns `{:ok, doc}` or `{:error, reason}`
  without touching the input. The editor's history is a list of these
  immutable documents.

  `normalize/1` is the gate for anything read from storage or handed in:
  it fixes ids, drops unknown breakpoints and properties, casts props, and
  keeps unknown component types as they are (so removing a contributing
  module does not destroy content), though they render as nothing.
  """

  alias PhoenixKitVisualBuilder.Components
  alias PhoenixKitVisualBuilder.Style

  @schema 1
  @id_pattern ~r/\A[a-z0-9]{4,24}\z/
  @max_depth 40
  @max_unknown_props 20_000
  @max_nodes 5_000

  @type node_map :: map()
  @type doc :: %{required(String.t()) => term()}
  @type position :: :before | :after | :inside

  @doc "The current document schema version."
  @spec schema() :: pos_integer()
  def schema, do: @schema

  @doc "A new document: an empty root with its default styles."
  @spec new_document() :: doc()
  def new_document do
    %{"schema" => @schema, "vars" => %{}, "root" => new_node!("root")}
  end

  @doc "A fresh id for a node."
  @spec new_id() :: String.t()
  def new_id do
    6 |> :crypto.strong_rand_bytes() |> Base.encode32(case: :lower, padding: false)
  end

  @doc "Whether `id` has the shape of a node id (the renderer puts it in a class name)."
  @spec valid_id?(term()) :: boolean()
  def valid_id?(id) when is_binary(id), do: Regex.match?(@id_pattern, id)
  def valid_id?(_id), do: false

  @doc "A new node of a registered `type` with its default props and styles."
  @spec new_node(String.t()) :: {:ok, node_map()} | {:error, String.t()}
  def new_node(type) do
    case Components.get(type) do
      nil ->
        {:error, "unknown component"}

      mod ->
        {:ok,
         %{
           "id" => new_id(),
           "type" => type,
           "props" => mod.default_props(),
           "styles" => Style.clean(mod.default_styles()),
           "classes" => [],
           "hidden" => [],
           "children" => []
         }}
    end
  end

  defp new_node!(type) do
    {:ok, node} = new_node(type)
    node
  end

  # ── reading ─────────────────────────────────────────────────────────

  @doc "The node with `id`, or `nil`."
  @spec find(doc(), String.t()) :: node_map() | nil
  def find(%{"root" => root}, id), do: find_node(root, id)

  defp find_node(%{"id" => id} = node, id), do: node

  defp find_node(%{"children" => children}, id) do
    Enum.find_value(children, &find_node(&1, id))
  end

  @doc "The parent of the node with `id`, or `nil` for the root or an unknown id."
  @spec parent(doc(), String.t()) :: node_map() | nil
  def parent(%{"root" => root}, id), do: find_parent(root, id)

  defp find_parent(%{"children" => children} = node, id) do
    if Enum.any?(children, &(&1["id"] == id)),
      do: node,
      else: Enum.find_value(children, &find_parent(&1, id))
  end

  @doc "The ids from the root down to (and including) `id`; `[]` if absent."
  @spec path(doc(), String.t()) :: [String.t()]
  def path(%{"root" => root}, id), do: root |> find_path(id) |> List.wrap() |> List.flatten()

  defp find_path(%{"id" => id}, id), do: [id]

  defp find_path(%{"id" => node_id, "children" => children}, id) do
    Enum.find_value(children, fn child ->
      case find_path(child, id) do
        nil -> nil
        path -> [node_id | path]
      end
    end)
  end

  @doc "Every node, depth first, with its depth: `[{node, depth}]`."
  @spec flatten(doc()) :: [{node_map(), non_neg_integer()}]
  def flatten(%{"root" => root}), do: do_flatten(root, 0)

  defp do_flatten(node, depth) do
    [{node, depth} | Enum.flat_map(node["children"], &do_flatten(&1, depth + 1))]
  end

  @doc "Whether `ancestor_id` is `id` or one of its ancestors."
  @spec descendant_or_self?(doc(), String.t(), String.t()) :: boolean()
  def descendant_or_self?(doc, id, ancestor_id), do: ancestor_id in path(doc, id)

  # ── changing ────────────────────────────────────────────────────────

  @doc """
  Inserts a new node of `type` relative to `target_id`: `:inside` appends
  it to the target's children, `:before`/`:after` make it the target's
  sibling. Returns the document and the new node's id.
  """
  @spec insert(doc(), String.t(), String.t(), position()) ::
          {:ok, doc(), String.t()} | {:error, String.t()}
  def insert(doc, type, target_id, position) do
    with mod when is_atom(mod) <- Components.get(type) || {:error, "unknown component"},
         true <- mod.insertable?() || {:error, "this component cannot be inserted"},
         {:ok, node} <- new_node(type),
         {:ok, doc} <- place(doc, node, target_id, position) do
      {:ok, doc, node["id"]}
    end
  end

  @doc """
  Inserts a node built elsewhere (a paste) relative to `target_id`. The node
  is untrusted: it is normalised and given fresh ids first. Returns the new
  id of its top node.
  """
  @spec insert_node(doc(), term(), String.t(), position()) ::
          {:ok, doc(), String.t()} | {:error, String.t()}
  def insert_node(doc, node, target_id, position) when is_map(node) do
    case normalize(%{"root" => %{"type" => "root", "children" => [node]}}) do
      # Normalising cuts what is too deep or too large: refuse rather than
      # paste part of it.
      %{"root" => %{"children" => [clean]}} ->
        cond do
          count_nodes(clean) < raw_count(node) ->
            {:error, "this is too large or too deeply nested to paste"}

          Enum.any?(do_flatten(clean, 0), fn {n, _} -> Components.get(n["type"]) == nil end) ->
            {:error, "this contains a component that is not installed"}

          true ->
            place_new(doc, reid(clean), target_id, position)
        end

      _ ->
        {:error, "this cannot be placed here"}
    end
  end

  def insert_node(_doc, _node, _target_id, _position), do: {:error, "not an element"}

  @doc "Moves the node `id` relative to `target_id`."
  @spec move(doc(), String.t(), String.t(), position()) :: {:ok, doc()} | {:error, String.t()}
  def move(doc, id, target_id, position) do
    cond do
      id == doc["root"]["id"] ->
        {:error, "the page itself cannot move"}

      find(doc, id) == nil ->
        {:error, "no such node"}

      descendant_or_self?(doc, target_id, id) ->
        {:error, "a node cannot move into itself"}

      true ->
        node = find(doc, id)
        {:ok, without} = delete(doc, id)
        place(without, node, target_id, position)
    end
  end

  @doc "Deletes the node `id` and everything inside it."
  @spec delete(doc(), String.t()) :: {:ok, doc()} | {:error, String.t()}
  def delete(doc, id) do
    cond do
      id == doc["root"]["id"] -> {:error, "the page itself cannot be deleted"}
      find(doc, id) == nil -> {:error, "no such node"}
      true -> {:ok, update_in(doc, ["root"], &remove_node(&1, id))}
    end
  end

  defp remove_node(node, id) do
    children =
      node["children"]
      |> Enum.reject(&(&1["id"] == id))
      |> Enum.map(&remove_node(&1, id))

    %{node | "children" => children}
  end

  @doc """
  Copies the node `id` (with fresh ids throughout) right after itself.
  Returns the document and the copy's id.
  """
  @spec duplicate(doc(), String.t()) :: {:ok, doc(), String.t()} | {:error, String.t()}
  def duplicate(doc, id) do
    case find(doc, id) do
      nil ->
        {:error, "no such node"}

      %{"type" => "root"} ->
        {:error, "the page itself cannot be duplicated"}

      node ->
        copy = reid(node)

        with {:ok, doc} <- place(doc, copy, id, :after), do: {:ok, doc, copy["id"]}
    end
  end

  @doc """
  Wraps the node `id` in a new node of `type` (a Div by default) placed
  where it was. Returns the document and the wrapper's id.
  """
  @spec wrap(doc(), String.t(), String.t()) :: {:ok, doc(), String.t()} | {:error, String.t()}
  def wrap(doc, id, type \\ "div") do
    with %{} <- find(doc, id) || {:error, "no such node"},
         true <- id != doc["root"]["id"] || {:error, "the page itself cannot be wrapped"},
         true <-
           (Components.get(type) && Components.get(type).insertable?() &&
              Components.container?(type)) || {:error, "cannot wrap in that"},
         {:ok, wrapper} <- new_node(type),
         {:ok, doc} <- place(doc, wrapper, id, :before),
         {:ok, doc} <- move(doc, id, wrapper["id"], :inside) do
      {:ok, doc, wrapper["id"]}
    end
  end

  @doc """
  Replaces the node `id` by its children, in its place: the opposite of
  `wrap/3`. Its own styles go with it. Returns the document and the id of
  the first child (`nil` when it had none).
  """
  @spec unwrap(doc(), String.t()) :: {:ok, doc(), String.t() | nil} | {:error, String.t()}
  def unwrap(doc, id) do
    with %{} = node <- find(doc, id) || {:error, "no such node"},
         %{} = parent <- parent(doc, id) || {:error, "the page itself cannot be unwrapped"},
         true <-
           unwrappable?(node["type"]) || {:error, "only a container can be unwrapped"},
         :ok <- accepts_all(parent, node["children"]) do
      children =
        Enum.flat_map(parent["children"], fn
          %{"id" => ^id} -> node["children"]
          child -> [child]
        end)

      doc =
        update_in(
          doc,
          ["root"],
          &replace_node(&1, parent["id"], %{parent | "children" => children})
        )

      {:ok, doc, Enum.at(Enum.map(node["children"], & &1["id"]), 0)}
    end
  end

  defp accepts_all(parent, children) do
    case Enum.find(children, &(not Components.accepts?(parent["type"], &1["type"]))) do
      nil -> :ok
      child -> {:error, "#{label(parent["type"])} cannot contain #{label(child["type"])}"}
    end
  end

  @doc """
  Turns the node `id` into a `type` element, keeping its id, styles and
  children, and carrying its text over when both components have text.
  """
  @spec convert(doc(), String.t(), String.t()) :: {:ok, doc()} | {:error, String.t()}
  def convert(doc, id, type) do
    with %{} = node <- find(doc, id) || {:error, "no such node"},
         %{} = parent <- parent(doc, id) || {:error, "the page itself cannot change type"},
         mod when is_atom(mod) <- Components.get(type) || {:error, "unknown component"},
         true <- mod.insertable?() || {:error, "this component cannot be inserted"},
         true <-
           Components.accepts?(parent["type"], type) ||
             {:error, "#{label(parent["type"])} cannot contain #{label(type)}"},
         :ok <- accepts_all(%{"type" => type}, node["children"]),
         :ok <- keeps_text(node, mod) do
      update_node(doc, id, fn node ->
        {:ok, %{node | "type" => type, "props" => converted_props(node, mod)}}
      end)
    end
  end

  defp keeps_text(node, mod) do
    old = Components.get(node["type"])
    text = old && old.text_prop() && node["props"][old.text_prop()]

    if is_binary(text) and text != "" and mod.text_prop() == nil,
      do: {:error, "#{label(mod.type())} has no text: it would be lost"},
      else: :ok
  end

  defp converted_props(node, mod) do
    old = Components.get(node["type"])
    text = old && old.text_prop() && node["props"][old.text_prop()]

    props =
      if mod.text_prop() && is_binary(text),
        do: Map.put(mod.default_props(), mod.text_prop(), text),
        else: mod.default_props()

    mod.cast_props(props)
  end

  @doc "Moves the node `id` one place up (`:up`) or down (`:down`) among its siblings."
  @spec move_step(doc(), String.t(), :up | :down) :: {:ok, doc()} | {:error, String.t()}
  def move_step(doc, id, direction) when direction in [:up, :down] do
    with %{} = parent <- parent(doc, id) || {:error, "the page itself cannot move"} do
      ids = Enum.map(parent["children"], & &1["id"])
      index = Enum.find_index(ids, &(&1 == id))

      case direction do
        :up when index > 0 -> move(doc, id, Enum.at(ids, index - 1), :before)
        :down when index < length(ids) - 1 -> move(doc, id, Enum.at(ids, index + 1), :after)
        # Already first or last: nothing to do.
        _ -> {:ok, doc}
      end
    end
  end

  @doc "Hides (or shows) the node `id` on the screens of breakpoint `bp` only."
  @spec put_hidden(doc(), String.t(), String.t(), boolean()) ::
          {:ok, doc()} | {:error, String.t()}
  def put_hidden(doc, id, bp, hidden?) do
    cond do
      not PhoenixKitVisualBuilder.Breakpoints.valid?(bp) ->
        {:error, "unknown breakpoint"}

      id == doc["root"]["id"] ->
        {:error, "the page itself cannot be hidden"}

      true ->
        update_node(doc, id, &{:ok, toggle_hidden(&1, bp, hidden?)})
    end
  end

  # A container, or a box whose component is not installed: its children
  # can still be lifted out of it.
  defp unwrappable?(type), do: Components.container?(type) or Components.get(type) == nil

  defp toggle_hidden(node, bp, hidden?) do
    current = node["hidden"] || []
    list = if hidden?, do: [bp | current], else: List.delete(current, bp)
    Map.put(node, "hidden", clean_hidden(list))
  end

  @doc "Gives a subtree fresh ids throughout."
  @spec reid(node_map()) :: node_map()
  def reid(node) do
    %{node | "id" => new_id(), "children" => Enum.map(node["children"], &reid/1)}
  end

  @doc "Replaces the props of `id` with `props`, cast by its component."
  @spec put_props(doc(), String.t(), map()) :: {:ok, doc()} | {:error, String.t()}
  def put_props(_doc, _id, props) when not is_map(props), do: {:error, "invalid props"}

  def put_props(doc, id, props) do
    update_node(doc, id, fn node ->
      case Components.get(node["type"]) do
        nil -> {:error, "unknown component"}
        mod -> {:ok, %{node | "props" => mod.cast_props(Map.merge(node["props"], props))}}
      end
    end)
  end

  @doc "Sets (or, for an empty value, removes) one style of `id` at `breakpoint`."
  @spec put_style(doc(), String.t(), String.t(), String.t(), String.t() | nil) ::
          {:ok, doc()} | {:error, String.t()}
  def put_style(doc, id, breakpoint, prop, value) do
    update_node(doc, id, fn node ->
      with {:ok, styles} <- Style.put(node["styles"], breakpoint, prop, value) do
        {:ok, %{node | "styles" => styles}}
      end
    end)
  end

  @doc "Replaces every style of `id` at `breakpoint` (paste styles); `%{}` clears it."
  @spec replace_styles(doc(), String.t(), String.t(), map()) ::
          {:ok, doc()} | {:error, String.t()}
  def replace_styles(doc, id, breakpoint, decls) when is_map(decls) do
    update_node(doc, id, fn node ->
      cleaned = Style.clean(%{breakpoint => decls})

      styles =
        case Map.get(cleaned, breakpoint) do
          nil -> Map.delete(node["styles"], breakpoint)
          decls -> Map.put(node["styles"], breakpoint, decls)
        end

      {:ok, %{node | "styles" => styles}}
    end)
  end

  def replace_styles(_doc, _id, _breakpoint, _decls), do: {:error, "invalid styles"}

  @doc "Sets (or, for an empty value, removes) a document variable."
  @spec put_var(doc(), String.t(), String.t() | nil) :: {:ok, doc()} | {:error, String.t()}
  def put_var(doc, name, value) do
    cond do
      not Style.valid_var_name?(name) ->
        {:error, "a variable name is lower-case letters, digits and hyphens"}

      value in [nil, ""] ->
        {:ok, Map.update(doc, "vars", %{}, &Map.delete(&1, name))}

      not Map.has_key?(doc["vars"] || %{}, name) and
          map_size(doc["vars"] || %{}) >= Style.max_vars() ->
        {:error, "a page has at most #{Style.max_vars()} variables"}

      true ->
        with {:ok, value} <- Style.validate_value(value) do
          {:ok, Map.update(doc, "vars", %{name => value}, &Map.put(&1, name, value))}
        end
    end
  end

  defp update_node(doc, id, fun) do
    case find(doc, id) do
      nil ->
        {:error, "no such node"}

      node ->
        with {:ok, updated} <- fun.(node) do
          {:ok, update_in(doc, ["root"], &replace_node(&1, id, updated))}
        end
    end
  end

  defp replace_node(%{"id" => id}, id, updated), do: updated

  defp replace_node(node, id, updated) do
    %{node | "children" => Enum.map(node["children"], &replace_node(&1, id, updated))}
  end

  # Puts `node` relative to `target_id`, checking the child policy of the
  # parent it lands in.
  defp place(_doc, _node, _target_id, position) when position not in [:inside, :before, :after],
    do: {:error, "unknown position"}

  defp place(doc, node, target_id, position) do
    target = find(doc, target_id)
    {parent, index} = landing(doc, target, position)

    cond do
      target == nil ->
        {:error, "no such node"}

      parent == nil ->
        {:error, "nothing can be placed beside the page itself"}

      not Components.accepts?(parent["type"], node["type"]) ->
        {:error, "#{label(parent["type"])} cannot contain #{label(node["type"])}"}

      count_nodes(doc["root"]) + count_nodes(node) > @max_nodes ->
        {:error, "the document is too large"}

      # Deeper than normalize/1 keeps: refuse now rather than lose it on reload.
      length(path(doc, parent["id"])) - 1 + height(node) > @max_depth ->
        {:error, "elements cannot be nested more than #{@max_depth} deep"}

      true ->
        children = List.insert_at(parent["children"], index, node)

        {:ok,
         update_in(
           doc,
           ["root"],
           &replace_node(&1, parent["id"], %{parent | "children" => children})
         )}
    end
  end

  # The parent a node placed `position` to `target` lands in, and where.
  defp landing(_doc, nil, _position), do: {nil, nil}
  defp landing(_doc, target, :inside), do: {target, length(target["children"])}

  defp landing(doc, target, position) do
    case parent(doc, target["id"]) do
      nil ->
        {nil, nil}

      parent ->
        index = Enum.find_index(parent["children"], &(&1["id"] == target["id"]))
        {parent, if(position == :after, do: index + 1, else: index)}
    end
  end

  defp label(type) do
    case Components.get(type) do
      nil -> type
      mod -> mod.label()
    end
  end

  defp count_nodes(node), do: 1 + Enum.reduce(node["children"], 0, &(count_nodes(&1) + &2))

  defp place_new(doc, node, target_id, position) do
    with {:ok, doc} <- place(doc, node, target_id, position), do: {:ok, doc, node["id"]}
  end

  # Map nodes in an untrusted subtree, stopping once past the size limit.
  defp raw_count(node), do: raw_count(node, 0)

  defp raw_count(_node, acc) when acc > @max_nodes, do: acc

  defp raw_count(node, acc) when is_map(node) do
    children = if is_list(node["children"]), do: node["children"], else: []
    Enum.reduce(children, acc + 1, &raw_count/2)
  end

  defp raw_count(_node, acc), do: acc

  defp height(node), do: 1 + Enum.reduce(node["children"], 0, &max(height(&1), &2))

  # ── normalising ─────────────────────────────────────────────────────

  @doc """
  Turns anything into a valid document. Ids that are missing, malformed or
  duplicated are replaced; props are cast by their component; styles are
  cleaned; a root of the wrong type is wrapped; trees deeper than
  #{@max_depth} levels or larger than #{@max_nodes} nodes are cut.
  """
  @spec normalize(term()) :: doc()
  def normalize(%{"root" => %{} = root} = doc) do
    root =
      if root["type"] == "root" do
        {root, _seen, _count} = normalize_node(root, 0, MapSet.new(), 0)
        root
      else
        # Wrapped in a root, the node starts one level down.
        {node, _seen, _count} = normalize_node(root, 1, MapSet.new(), 1)
        %{new_node!("root") | "children" => [node]}
      end

    %{"schema" => @schema, "vars" => Style.clean_vars(doc["vars"]), "root" => root}
  end

  def normalize(_other), do: new_document()

  defp clean_classes(classes) when is_list(classes) do
    classes
    |> Enum.filter(&(is_binary(&1) and Regex.match?(~r/\A[a-z0-9][a-z0-9-]{0,39}\z/, &1)))
    |> Enum.uniq()
    |> Enum.take(20)
  end

  defp clean_classes(_classes), do: []

  # The breakpoints a node is hidden on, in breakpoint order.
  defp clean_hidden(hidden) when is_list(hidden),
    do: Enum.filter(PhoenixKitVisualBuilder.Breakpoints.keys(), &(&1 in hidden))

  defp clean_hidden(_hidden), do: []

  defp normalize_node(node, depth, seen, count) when is_map(node) do
    type = node_type(node["type"])
    id = node["id"]
    id = if valid_id?(id) and not MapSet.member?(seen, id), do: id, else: new_id()

    {children, seen, count} =
      node
      |> raw_children(type, depth)
      |> Enum.reduce({[], MapSet.put(seen, id), count + 1}, fn child, {acc, seen, count} ->
        if count >= @max_nodes do
          {acc, seen, count}
        else
          {child, seen, count} = normalize_node(child, depth + 1, seen, count)
          {[child | acc], seen, count}
        end
      end)

    {%{
       "id" => id,
       "type" => type,
       "props" => normalize_props(type, node["props"]),
       "styles" => Style.clean(node["styles"]),
       "classes" => clean_classes(node["classes"]),
       "hidden" => if(type == "root", do: [], else: clean_hidden(node["hidden"])),
       "children" => Enum.reverse(children)
     }, seen, count}
  end

  defp normalize_props(type, props) do
    props = if is_map(props), do: props, else: %{}

    case Components.get(type) do
      # Kept as stored for the day the component is installed again, unless
      # oversized: nothing can edit or render them meanwhile.
      nil -> if :erlang.external_size(props) <= @max_unknown_props, do: props, else: %{}
      mod -> mod.cast_props(props)
    end
  end

  # The children worth keeping: maps, within the depth limit, and each one
  # a type the parent accepts (an unknown parent or child type is kept, so
  # uninstalling a component loses nothing).
  defp raw_children(node, type, depth) do
    children = if is_list(node["children"]), do: node["children"], else: []

    if depth >= @max_depth do
      []
    else
      Enum.filter(children, &(is_map(&1) and child_allowed?(type, &1["type"])))
    end
  end

  # A type as normalize keeps it: a string of sensible length, else "div".
  defp node_type(type) when is_binary(type) and byte_size(type) <= 80, do: type
  defp node_type(_type), do: "div"

  defp child_allowed?(parent_type, child_type) do
    child_type = node_type(child_type)

    cond do
      child_type == "root" -> false
      Components.get(parent_type) == nil -> true
      Components.get(child_type) == nil -> Components.container?(parent_type)
      true -> Components.accepts?(parent_type, child_type)
    end
  end
end
