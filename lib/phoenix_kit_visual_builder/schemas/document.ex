defmodule PhoenixKitVisualBuilder.Schemas.Document do
  @moduledoc """
  A built document: its metadata, the draft being edited, and the published
  copy the public page serves.

  `draft` and `published` are document trees (`PhoenixKitVisualBuilder.Tree`).
  `draft_revision` goes up by one on every saved change; a save names the
  revision it was based on and is refused when another save got there first,
  so a second tab cannot silently overwrite newer work. `published_revision`
  records which draft revision went live.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:uuid, UUIDv7, autogenerate: true}

  @kinds ~w(page email fragment)
  @slug_format ~r/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/

  @type t :: %__MODULE__{}

  schema "phoenix_kit_visual_builder_documents" do
    field(:title, :string)
    field(:slug, :string)
    field(:kind, :string, default: "page")
    field(:description, :string)
    field(:draft, :map, default: %{})
    field(:draft_revision, :integer, default: 1)
    field(:published, :map)
    field(:published_revision, :integer)
    field(:published_at, :utc_datetime_usec)
    field(:published_by_uuid, UUIDv7)
    field(:created_by_uuid, UUIDv7)
    field(:updated_by_uuid, UUIDv7)

    timestamps(type: :utc_datetime_usec)
  end

  @doc "The document kinds the schema accepts."
  @spec kinds() :: [String.t()]
  def kinds, do: @kinds

  @doc "The slug format: lower-case words and digits joined by single hyphens."
  @spec slug_format() :: Regex.t()
  def slug_format, do: @slug_format

  @doc "Changeset for creating a document."
  @spec create_changeset(t(), map()) :: Ecto.Changeset.t()
  def create_changeset(document, attrs) do
    document
    |> cast(attrs, [
      :title,
      :slug,
      :kind,
      :description,
      :draft,
      :created_by_uuid,
      :updated_by_uuid
    ])
    |> validate_meta()
    |> validate_inclusion(:kind, @kinds)
    |> validate_required([:draft])
  end

  @doc "Changeset for the title, slug and description."
  @spec meta_changeset(t(), map()) :: Ecto.Changeset.t()
  def meta_changeset(document, attrs) do
    document
    |> cast(attrs, [:title, :slug, :description, :updated_by_uuid])
    |> validate_meta()
  end

  defp validate_meta(changeset) do
    changeset
    |> update_change(:title, &String.trim/1)
    |> update_change(:slug, &(&1 |> String.trim() |> String.downcase()))
    |> validate_required([:title, :slug])
    |> validate_length(:title, max: 255)
    |> validate_length(:slug, max: 160)
    |> validate_length(:description, max: 1000)
    |> validate_format(:slug, @slug_format,
      message: "use lower-case letters, digits and single hyphens"
    )
    |> unique_constraint(:slug, name: :phoenix_kit_visual_builder_documents_slug_index)
  end
end
