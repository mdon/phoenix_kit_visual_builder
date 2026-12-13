defmodule PhoenixKitVisualBuilder.Paths do
  @moduledoc """
  Every path the module links to, through `PhoenixKit.Utils.Routes.path/1`
  so the host's URL prefix and locale are honoured.
  """

  alias PhoenixKit.Utils.Routes

  @base "/admin/visual-builder"

  @doc "The document list."
  @spec index() :: String.t()
  def index, do: Routes.path(@base)

  @doc "The editor of a document."
  @spec edit(String.t()) :: String.t()
  def edit(uuid), do: Routes.path("#{@base}/#{uuid}/edit")

  @doc "The full-page preview of a document's draft (admins only)."
  @spec preview(String.t()) :: String.t()
  def preview(uuid), do: Routes.path("#{@base}/#{uuid}/preview")

  @doc "The public page of a published document."
  @spec page(String.t()) :: String.t()
  def page(slug), do: Routes.path("/pages/#{slug}")

  @doc "The site's front page."
  @spec front_page() :: String.t()
  def front_page, do: Routes.path("/")
end
