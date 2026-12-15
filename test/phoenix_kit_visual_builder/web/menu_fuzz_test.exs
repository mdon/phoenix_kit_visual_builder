defmodule PhoenixKitVisualBuilder.Web.MenuFuzzTest do
  use PhoenixKitVisualBuilder.LiveCase

  test "junk menu payloads never crash the demo", %{conn: conn} do
    {:ok, view, _} = live(conn, "/demo")
    tree = :sys.get_state(view.pid).socket.assigns.tree
    id = hd(tree["root"]["children"])["id"]
    root = tree["root"]["id"]
    junk = [nil, 1, "x", %{}, [1, 2], String.duplicate("a", 5000)]

    targets =
      for s <- ["node", "palette", "prop", "x", 1, nil],
          v <- junk,
          do: %{"surface" => s, "id" => v, "zone" => v, "type" => v, "prop" => v}

    for t <- targets ++ junk,
        do: render_hook(view, "menu_open", %{"target" => t, "has_clipboard" => t})

    actions =
      ~w(insert add_section duplicate delete wrap unwrap move convert prop style promote copy cut paste
                 edit_text retarget copy_styles paste_styles clear_styles copy_value paste_value inspect
                 page_settings undo redo palette_insert noop bogus)

    for a <- actions,
        args <-
          junk ++
            [
              %{"set" => %{"color" => 1}},
              %{"set" => List.duplicate(1, 3)},
              %{"type" => "div", "position" => "inside"},
              %{"key" => "tag", "value" => "script"},
              %{"prop" => "color"},
              %{"prop" => 1},
              %{"dir" => "sideways"},
              %{"group" => 1}
            ],
        target <- [id, root] do
      render_hook(view, "menu_run", %{
        "id" => target,
        "bp" => "base",
        "action" => a,
        "args" => args,
        "node" => args
      })
    end

    assert Process.alive?(view.pid)
    t = :sys.get_state(view.pid).socket.assigns.tree
    assert PhoenixKitVisualBuilder.Tree.normalize(t) == t
  end
end
