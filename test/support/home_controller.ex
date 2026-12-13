defmodule PhoenixKitVisualBuilder.Test.HomeController do
  @moduledoc "Stands in for a host's own `/`, which the front-page plug falls through to."
  use Phoenix.Controller, formats: [:html]

  def index(conn, _params), do: Plug.Conn.send_resp(conn, 200, "host home")
end
