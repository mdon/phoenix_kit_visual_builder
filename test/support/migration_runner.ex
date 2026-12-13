defmodule PhoenixKitVisualBuilder.Test.MigrationRunner do
  @moduledoc "Runs the module's migration chain in the test database (from test_helper.exs)."
  use Ecto.Migration

  def up, do: PhoenixKitVisualBuilder.Migrations.up(prefix: "public")
  def down, do: PhoenixKitVisualBuilder.Migrations.down(prefix: "public", version: 0)
end
