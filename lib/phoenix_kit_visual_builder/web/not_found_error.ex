defmodule PhoenixKitVisualBuilder.Web.NotFoundError do
  @moduledoc "Raised for a page that does not exist or is not published; the host renders its 404."
  defexception message: "page not found", plug_status: 404
end
