defmodule PhoenixKitVisualBuilder.Gettext do
  @moduledoc """
  Gettext backend for `phoenix_kit_visual_builder`. The catalogue lives in
  this package's `priv/gettext`. Refresh it with `mix gettext.extract --merge`.
  """
  use Gettext.Backend, otp_app: :phoenix_kit_visual_builder
end
