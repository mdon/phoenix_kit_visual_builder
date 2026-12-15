defmodule PhoenixKitVisualBuilder.Style do
  @moduledoc """
  A node's styles: checking them, and turning a document's styles into CSS.

  Styles are stored per breakpoint as plain CSS property/value pairs,
  `%{"base" => %{"display" => "grid"}, "mobile" => %{...}}`. They reach the
  page inside one `<style>` element, so every value is untrusted text headed
  for a stylesheet. A value is accepted only when:

    * its property is on the allowlist (`PhoenixKitVisualBuilder.StyleSchema.properties/0`);
    * it holds none of `; { } < > \\ @ !`, no comment marker, and no control
      character, so it cannot end the declaration, open a rule or an at-rule,
      add `!important`, or close the `<style>` element;
    * its quotes and parentheses balance;
    * every function it calls is on a fixed allowlist (maths, colour,
      gradients, transforms, grid tracks, `var()`). Anything that loads a
      resource (`url()`, `image-set()`, `image()`, `element()`, `src()`, …)
      is not on it, so a style can never make the page fetch something.

  Whitespace is collapsed to single spaces and values are capped at
  #{400} characters.
  """

  alias PhoenixKitVisualBuilder.Breakpoints
  alias PhoenixKitVisualBuilder.StyleSchema

  @max_length 400

  @functions ~w(
    calc min max clamp var repeat minmax fit-content
    rgb rgba hsl hsla hwb lab lch oklab oklch color color-mix light-dark
    linear-gradient radial-gradient conic-gradient
    repeating-linear-gradient repeating-radial-gradient repeating-conic-gradient
    translate translatex translatey translatez translate3d
    scale scalex scaley scalez scale3d
    rotate rotatex rotatey rotatez rotate3d
    skew skewx skewy matrix matrix3d perspective
    cubic-bezier steps
  )

  # Shorthands are written before longhands so `margin: 0` followed by
  # `margin-top: 8px` keeps the longhand, whatever order a map yields. The
  # border family nests: `border`, then `border-width`/`-style`/`-color`
  # (all four sides), then one side's `border-top`, then the longhands.
  @shorthands ~w(
    background border border-radius flex flex-flow font gap grid grid-template
    grid-area grid-column grid-row inset list-style margin outline overflow padding
    place-items place-content place-self text-decoration transition
  )
  @mid_shorthands ~w(border-width border-style border-color)
  @side_shorthands ~w(border-top border-right border-bottom border-left)

  @type styles :: %{optional(String.t()) => %{optional(String.t()) => String.t()}}

  @doc """
  Checks one value for `prop`. Returns the normalised value, or an error
  naming why it was refused.
  """
  @spec validate(String.t(), term()) :: {:ok, String.t()} | {:error, String.t()}
  def validate(prop, value) do
    if StyleSchema.allowed_property?(prop) do
      with {:ok, value} <- validate_value(value), do: check_keywords(prop, value)
    else
      {:error, "unknown property"}
    end
  end

  @doc """
  Checks a value without a property: the rules every value meets. Used for
  CSS variables, whose value may stand in for any property's.
  """
  @spec validate_value(term()) :: {:ok, String.t()} | {:error, String.t()}
  def validate_value(value) when is_binary(value) do
    value = value |> String.replace(~r/\s+/u, " ") |> String.trim()

    cond do
      value == "" ->
        {:error, "empty value"}

      String.length(value) > @max_length ->
        {:error, "value is too long"}

      Regex.match?(~r/[;{}<>\\@!]|\/\*|\*\/|[\x00-\x1f\x7f]/u, value) ->
        {:error, "value contains a character that is not allowed"}

      not brackets_balanced?(value) ->
        {:error, "unbalanced brackets"}

      true ->
        check_structure(value)
    end
  end

  def validate_value(_value), do: {:error, "value must be text"}

  # Square brackets (grid line names) must pair up outside quotes: an open
  # one would swallow the rest of the stylesheet.
  # ( and [ nest properly outside quotes: `calc([1px)]` would leave a
  # block open in the browser's parser and swallow the rules after it.
  defp brackets_balanced?(value) do
    value
    |> String.to_charlist()
    |> Enum.reduce_while({nil, []}, fn
      q, {nil, st} when q in [?", ?'] -> {:cont, {q, st}}
      q, {q, st} -> {:cont, {nil, st}}
      _c, {quote, st} when quote != nil -> {:cont, {quote, st}}
      open, {nil, st} when open in [?(, ?[] -> {:cont, {nil, [open | st]}}
      ?), {nil, [?( | st]} -> {:cont, {nil, st}}
      ?], {nil, [?[ | st]} -> {:cont, {nil, st}}
      close, _acc when close in [?), ?]] -> {:halt, :error}
      _c, acc -> {:cont, acc}
    end)
    |> case do
      {_quote, []} -> true
      _ -> false
    end
  end

  @global_keywords ~w(inherit initial unset revert)

  # A property the inspector edits with a fixed list takes only those
  # keywords, a CSS-wide keyword, or a variable.
  defp check_keywords(prop, value) do
    case StyleSchema.keywords(prop) do
      nil ->
        {:ok, value}

      keywords ->
        if value in keywords or value in @global_keywords or
             Regex.match?(~r/\Avar\(--[a-z0-9-]+\)\z/, value),
           do: {:ok, value},
           else: {:error, "not a value #{prop} accepts"}
    end
  end

  @var_name ~r/\A[a-z][a-z0-9-]{0,39}\z/

  @max_vars 100

  @doc "The most variables a document keeps."
  @spec max_vars() :: pos_integer()
  def max_vars, do: @max_vars

  @doc """
  Cleans a document's CSS variables: names are lower-case words joined by
  hyphens (rendered as `--vb-<name>`), values meet `validate_value/1`; at
  most #{@max_vars} are kept.
  """
  @spec clean_vars(term()) :: %{optional(String.t()) => String.t()}
  def clean_vars(vars) when is_map(vars) do
    vars
    |> Enum.sort()
    |> Enum.take(@max_vars * 2)
    |> Enum.filter(fn {name, _} -> is_binary(name) and Regex.match?(@var_name, name) end)
    |> Enum.reduce(%{}, fn
      _pair, acc when map_size(acc) >= @max_vars ->
        acc

      {name, value}, acc ->
        case validate_value(value) do
          {:ok, value} -> Map.put(acc, name, value)
          {:error, _} -> acc
        end
    end)
  end

  def clean_vars(_vars), do: %{}

  @doc "Whether `name` is a valid variable name."
  @spec valid_var_name?(term()) :: boolean()
  def valid_var_name?(name) when is_binary(name), do: Regex.match?(@var_name, name)
  def valid_var_name?(_name), do: false

  defp check_structure(value) do
    case scan(String.to_charlist(value), nil, 0, [], []) do
      {:ok, functions} ->
        case functions |> Enum.reverse() |> Enum.find(&(&1 not in @functions)) do
          nil -> {:ok, value}
          name -> {:error, "#{name}() is not allowed"}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Walks the value once, tracking the open quote and paren depth, and
  # collects the name of every function call outside quotes.
  defp scan([], nil, 0, _ident, functions), do: {:ok, functions}
  defp scan([], nil, _depth, _ident, _functions), do: {:error, "unbalanced parentheses"}
  defp scan([], _quote, _depth, _ident, _functions), do: {:error, "unbalanced quotes"}

  defp scan([q | rest], nil, depth, _ident, functions) when q in [?", ?'],
    do: scan(rest, q, depth, [], functions)

  defp scan([q | rest], q, depth, _ident, functions), do: scan(rest, nil, depth, [], functions)

  defp scan([_c | rest], quote, depth, ident, functions) when quote != nil,
    do: scan(rest, quote, depth, ident, functions)

  defp scan([?( | rest], nil, depth, ident, functions) do
    functions =
      case ident do
        [] -> functions
        chars -> [chars |> Enum.reverse() |> List.to_string() |> String.downcase() | functions]
      end

    scan(rest, nil, depth + 1, [], functions)
  end

  defp scan([?) | _rest], nil, 0, _ident, _functions), do: {:error, "unbalanced parentheses"}

  defp scan([?) | rest], nil, depth, _ident, functions),
    do: scan(rest, nil, depth - 1, [], functions)

  defp scan([c | rest], nil, depth, ident, functions)
       when c in ?a..?z or c in ?A..?Z or c in ?0..?9 or c in [?-, ?_],
       do: scan(rest, nil, depth, [c | ident], functions)

  defp scan([_c | rest], nil, depth, _ident, functions), do: scan(rest, nil, depth, [], functions)

  @doc """
  Sets (or, for an empty value, removes) one property at one breakpoint.
  Breakpoints left empty are dropped.
  """
  @spec put(styles(), String.t(), String.t(), String.t() | nil) ::
          {:ok, styles()} | {:error, String.t()}
  def put(styles, breakpoint, prop, value) do
    cond do
      not Breakpoints.valid?(breakpoint) ->
        {:error, "unknown breakpoint"}

      not StyleSchema.allowed_property?(prop) ->
        {:error, "unknown property"}

      value in [nil, ""] or (is_binary(value) and String.trim(value) == "") ->
        {:ok, drop(styles, breakpoint, [prop])}

      true ->
        with {:ok, value} <- validate(prop, value) do
          {:ok, Map.update(styles, breakpoint, %{prop => value}, &Map.put(&1, prop, value))}
        end
    end
  end

  @doc "Removes `props` at `breakpoint`, dropping the breakpoint when it empties."
  @spec drop(styles(), String.t(), [String.t()]) :: styles()
  def drop(styles, breakpoint, props) do
    case Map.get(styles, breakpoint) do
      nil ->
        styles

      decls ->
        decls = Map.drop(decls, props)

        if decls == %{},
          do: Map.delete(styles, breakpoint),
          else: Map.put(styles, breakpoint, decls)
    end
  end

  @doc """
  Keeps only what `put/4` would have accepted: known breakpoints, allowed
  properties, valid values. Used on every document read from the database
  or handed in by a caller, so nothing stored bypasses the checks.
  """
  @spec clean(term()) :: styles()
  def clean(styles) when is_map(styles) do
    for {bp, decls} <- styles, Breakpoints.valid?(bp), is_map(decls), reduce: %{} do
      acc ->
        decls = clean_declarations(decls)
        if decls == %{}, do: acc, else: Map.put(acc, bp, decls)
    end
  end

  def clean(_styles), do: %{}

  defp clean_declarations(decls) do
    for {prop, value} <- decls, reduce: %{} do
      acc ->
        case validate(prop, value) do
          {:ok, value} -> Map.put(acc, prop, value)
          {:error, _} -> acc
        end
    end
  end

  @doc """
  The value of every property at `breakpoint` after inheritance: the
  breakpoint's own declarations over those of the wider breakpoints. As in
  the browser, a shorthand at a narrower breakpoint resets the longhands a
  wider one set (Tablet `padding` hides Desktop's `padding-top`).
  """
  @spec effective(styles(), String.t()) :: %{optional(String.t()) => String.t()}
  def effective(styles, breakpoint) do
    [breakpoint | Breakpoints.ancestors(breakpoint)]
    |> Enum.reverse()
    |> Enum.reduce(%{}, fn bp, acc ->
      decls = Map.get(styles, bp, %{})
      reset = decls |> Map.keys() |> Enum.flat_map(&StyleSchema.masks/1)
      acc |> Map.drop(reset) |> Map.merge(decls)
    end)
  end

  @doc """
  Where `prop`'s value at `breakpoint` comes from: `{:own, value}`,
  `{:inherited, from_breakpoint, value}`, or `:unset`.
  """
  @spec source(styles(), String.t(), String.t()) ::
          {:own, String.t()} | {:inherited, String.t(), String.t()} | :unset
  def source(styles, breakpoint, prop) do
    shorthands = StyleSchema.covering(prop)

    [breakpoint | Breakpoints.ancestors(breakpoint)]
    |> Enum.reduce_while(:unset, fn bp, :unset ->
      decls = Map.get(styles, bp, %{})

      cond do
        Map.has_key?(decls, prop) and bp == breakpoint -> {:halt, {:own, decls[prop]}}
        Map.has_key?(decls, prop) -> {:halt, {:inherited, bp, decls[prop]}}
        # A shorthand here resets whatever a wider breakpoint set.
        Enum.any?(shorthands, &Map.has_key?(decls, &1)) -> {:halt, :unset}
        true -> {:cont, :unset}
      end
    end)
  end

  @doc """
  The declarations of one breakpoint as CSS text, shorthands first, then
  alphabetical, so the output is stable and a longhand beats its shorthand.
  """
  @spec declarations(%{optional(String.t()) => String.t()}) :: String.t()
  def declarations(decls) do
    decls
    |> Enum.sort_by(fn {prop, _} -> order(prop) end)
    |> Enum.map_join(";", fn {prop, value} -> prop <> ":" <> value end)
  end

  @doc """
  Where `prop` goes in a breakpoint's declarations (see `declarations/1`):
  shorthands first, so a longhand beats its shorthand.
  """
  @spec order(String.t()) :: {0..3, String.t()}
  def order(prop), do: {rank(prop), prop}

  defp rank(prop) when prop in @shorthands, do: 0
  defp rank(prop) when prop in @mid_shorthands, do: 1
  defp rank(prop) when prop in @side_shorthands, do: 2
  defp rank(_prop), do: 3

  @doc """
  The stylesheet for a list of `{selector, styles}` pairs: every base rule,
  then one `@media (max-width: …)` block per narrower breakpoint.
  """
  @spec stylesheet([{String.t(), styles()}]) :: String.t()
  def stylesheet(rules) do
    Enum.map_join(Breakpoints.all(), fn bp ->
      body =
        for {selector, styles} <- rules,
            decls = Map.get(styles, bp.key),
            decls not in [nil, %{}],
            into: "",
            do: selector <> "{" <> declarations(decls) <> "}"

      cond do
        body == "" -> ""
        bp.max_width == nil -> body
        true -> "@media (max-width:#{bp.max_width}px){" <> body <> "}"
      end
    end)
  end
end
