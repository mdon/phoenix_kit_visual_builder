defmodule PhoenixKitVisualBuilder.Web.PageHTML do
  @moduledoc """
  Writes a built document as a complete HTML page.

  The page is standalone (the way Elementor's "Canvas" template is): no
  host layout, so it looks exactly like the editor's canvas, which renders
  the same tree with the same CSS into an empty frame. The one inline
  `<style>` carries the host's CSP style nonce when it has one.
  """

  alias PhoenixKitVisualBuilder.Renderer

  @page_css "html,body{margin:0;padding:0}"

  @preview_css ".vb-preview-bar{position:fixed;inset:auto 12px 12px auto;z-index:2147483647;" <>
                 "font:600 12px/1.2 system-ui,sans-serif;padding:8px 12px;border-radius:9999px;" <>
                 "background:#111827;color:#fff;box-shadow:0 4px 16px rgb(0 0 0/.25);opacity:.9}"

  @doc """
  The page for `tree` (a document tree) titled `title`.

  Options: `:description`, `:nonce` (the CSP style nonce), `:preview`
  (adds a "Draft preview" badge and `noindex`).
  """
  @spec render(map(), String.t(), keyword()) :: String.t()
  def render(tree, title, opts \\ []) do
    %{html: html, css: css} = Renderer.render(tree, target: :page)
    preview? = Keyword.get(opts, :preview, false)
    css = @page_css <> css <> if(preview?, do: @preview_css, else: "")

    IO.iodata_to_binary([
      "<!DOCTYPE html>\n<html lang=\"",
      Renderer.escape(Keyword.get(opts, :lang, "en")),
      "\"><head><meta charset=\"utf-8\">",
      "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">",
      "<title>",
      Renderer.escape(title),
      "</title>",
      description(Keyword.get(opts, :description)),
      if(preview?, do: "<meta name=\"robots\" content=\"noindex, nofollow\">", else: ""),
      "<style",
      nonce(Keyword.get(opts, :nonce)),
      ">",
      css,
      "</style></head><body>",
      html,
      if(preview?, do: "<div class=\"vb-preview-bar\">Draft preview</div>", else: ""),
      "</body></html>"
    ])
  end

  defp description(text) when is_binary(text) and text != "" do
    ["<meta name=\"description\" content=\"", Renderer.escape(text), "\">"]
  end

  defp description(_), do: ""

  defp nonce(value) when is_binary(value) and value != "",
    do: [" nonce=\"", Renderer.escape(value), "\""]

  defp nonce(_), do: ""
end
