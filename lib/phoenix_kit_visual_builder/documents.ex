defmodule PhoenixKitVisualBuilder.Documents do
  @moduledoc """
  Reading and writing built documents.

  Every tree read from the database passes through
  `PhoenixKitVisualBuilder.Tree.normalize/1`, and every tree written does
  too, so a document in memory is always valid whatever is stored.

  Saving is optimistic: `save_draft/4` names the `draft_revision` the
  change was based on and fails with `:stale` when the row has moved on.
  `publish/3` copies the draft to `published` in a transaction, but only the
  exact revision the editor last saw, so the page never goes live with work
  the publisher has not seen.

  The front page is a setting holding a document's uuid (so renaming the
  slug does not unhook it); `front_page/0` returns it only while it is
  published.
  """

  import Ecto.Query

  require Logger

  alias PhoenixKit.Settings
  alias PhoenixKitVisualBuilder.Schemas.Document
  alias PhoenixKitVisualBuilder.Templates
  alias PhoenixKitVisualBuilder.Tree

  @front_page_key "visual_builder_front_page_uuid"

  defp repo, do: PhoenixKit.RepoHelper.repo()

  # ── reading ─────────────────────────────────────────────────────────

  @doc "Every document, most recently changed first."
  @spec list_documents() :: [Document.t()]
  def list_documents do
    Document
    |> order_by(desc: :updated_at)
    |> repo().all()
    |> Enum.map(&normalize/1)
  end

  @doc "The document with `uuid`, or `nil` (also for a malformed uuid)."
  @spec get_document(term()) :: Document.t() | nil
  def get_document(uuid) do
    case Ecto.UUID.cast(uuid) do
      {:ok, uuid} -> Document |> repo().get(uuid) |> normalize()
      :error -> nil
    end
  end

  @doc "The published page (kind `\"page\"`) with `slug`, or `nil`."
  @spec get_published_by_slug(term()) :: Document.t() | nil
  def get_published_by_slug(slug) when is_binary(slug) do
    Document
    |> where([d], d.slug == ^slug and d.kind == "page" and not is_nil(d.published))
    |> repo().one()
    |> normalize()
  end

  def get_published_by_slug(_slug), do: nil

  defp normalize(nil), do: nil

  defp normalize(%Document{} = doc) do
    %{
      doc
      | draft: Tree.normalize(doc.draft),
        published: doc.published && Tree.normalize(doc.published)
    }
  end

  # ── writing ─────────────────────────────────────────────────────────

  @doc """
  Creates a document. `attrs` takes `"title"`, `"slug"` (derived from the
  title when blank), `"description"`, `"kind"` and `"template"` (a key of
  `PhoenixKitVisualBuilder.Templates.list/0`; default `"starter"`).
  """
  @spec create_document(map(), String.t() | nil) ::
          {:ok, Document.t()} | {:error, Ecto.Changeset.t()}
  def create_document(attrs, actor_uuid \\ nil) do
    attrs = stringify(attrs)
    title = Map.get(attrs, "title", "")

    slug =
      case Map.get(attrs, "slug") do
        blank when blank in [nil, ""] -> slugify(title)
        slug -> slug
      end

    template = Map.get(attrs, "template", "starter")

    result =
      %Document{}
      |> Document.create_changeset(
        attrs
        |> Map.put("slug", slug)
        |> Map.put("draft", template |> Templates.build() |> Tree.normalize())
        |> Map.put("created_by_uuid", actor_uuid)
        |> Map.put("updated_by_uuid", actor_uuid)
      )
      |> repo().insert()

    with {:ok, doc} <- result do
      log("visual_builder.document_created", doc, actor_uuid)
      {:ok, normalize(doc)}
    end
  end

  @doc "Changes the title, slug or description."
  @spec update_meta(Document.t(), map(), String.t() | nil) ::
          {:ok, Document.t()} | {:error, Ecto.Changeset.t()}
  def update_meta(%Document{} = doc, attrs, actor_uuid \\ nil) do
    doc
    |> Document.meta_changeset(attrs |> stringify() |> Map.put("updated_by_uuid", actor_uuid))
    |> repo().update(stale_error_field: :uuid)
    |> case do
      {:ok, doc} -> {:ok, normalize(doc)}
      error -> error
    end
  end

  @doc "A changeset for the metadata form."
  @spec change_meta(Document.t(), map()) :: Ecto.Changeset.t()
  def change_meta(%Document{} = doc, attrs \\ %{}), do: Document.meta_changeset(doc, attrs)

  @doc "A changeset for the new-document form."
  @spec change_new(map()) :: Ecto.Changeset.t()
  def change_new(attrs \\ %{}),
    do: Document.create_changeset(%Document{}, Map.put_new(stringify(attrs), "draft", %{}))

  @doc """
  Saves `draft` over the document's draft, if the stored revision is still
  `base_revision`. Returns the new revision.
  """
  @spec save_draft(String.t(), map(), integer(), String.t() | nil) ::
          {:ok, integer()} | {:error, :stale | :not_found}
  def save_draft(uuid, draft, base_revision, actor_uuid \\ nil) do
    now = DateTime.utc_now()
    draft = Tree.normalize(draft)

    {count, _} =
      Document
      |> where([d], d.uuid == ^uuid and d.draft_revision == ^base_revision)
      |> repo().update_all(
        set: [draft: draft, updated_at: now, updated_by_uuid: actor_uuid],
        inc: [draft_revision: 1]
      )

    cond do
      count == 1 -> {:ok, base_revision + 1}
      repo().get(Document, uuid) == nil -> {:error, :not_found}
      true -> {:error, :stale}
    end
  end

  @doc """
  Publishes the draft, if it is still at `revision` (the one the publisher
  was looking at).
  """
  @spec publish(String.t(), integer(), String.t() | nil) ::
          {:ok, Document.t()} | {:error, :stale | :not_found}
  def publish(uuid, revision, actor_uuid \\ nil) do
    repo().transaction(fn ->
      doc =
        Document
        |> where([d], d.uuid == ^uuid)
        |> lock("FOR UPDATE")
        |> repo().one()

      cond do
        doc == nil ->
          repo().rollback(:not_found)

        doc.draft_revision != revision ->
          repo().rollback(:stale)

        true ->
          doc
          |> Ecto.Changeset.change(
            published: Tree.normalize(doc.draft),
            published_revision: revision,
            published_at: DateTime.utc_now(),
            published_by_uuid: actor_uuid
          )
          |> repo().update!()
      end
    end)
    |> case do
      {:ok, doc} ->
        log("visual_builder.document_published", doc, actor_uuid, %{"revision" => revision})
        {:ok, normalize(doc)}

      error ->
        error
    end
  end

  @doc "Takes the document off the public site (the draft stays)."
  @spec unpublish(Document.t(), String.t() | nil) ::
          {:ok, Document.t()} | {:error, Ecto.Changeset.t()}
  def unpublish(%Document{} = doc, actor_uuid \\ nil) do
    doc
    |> Ecto.Changeset.change(published: nil, published_revision: nil, published_at: nil)
    |> repo().update(stale_error_field: :uuid)
    |> case do
      {:ok, doc} ->
        log("visual_builder.document_unpublished", doc, actor_uuid)
        {:ok, normalize(doc)}

      error ->
        error
    end
  end

  @doc "Deletes a document; if it was the front page, the front page is cleared."
  @spec delete_document(Document.t(), String.t() | nil) :: {:ok, Document.t()} | {:error, term()}
  def delete_document(%Document{} = doc, actor_uuid \\ nil) do
    # Gone already (another admin deleted it): an error, not a crash.
    with {:ok, deleted} <- repo().delete(doc, stale_error_field: :uuid) do
      if front_page_uuid() == doc.uuid, do: set_front_page(nil)
      log("visual_builder.document_deleted", deleted, actor_uuid)
      {:ok, deleted}
    end
  end

  # ── front page ──────────────────────────────────────────────────────

  @doc "The uuid set as the front page, or `nil`."
  @spec front_page_uuid() :: String.t() | nil
  def front_page_uuid do
    case Settings.get_setting_cached(@front_page_key, "") do
      value when is_binary(value) and value != "" -> value
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc "Sets the front page to `uuid`, or clears it with `nil`."
  @spec set_front_page(String.t() | nil) :: :ok | {:error, term()}
  def set_front_page(uuid) do
    case Settings.update_setting_with_module(@front_page_key, uuid || "", "visual_builder") do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "The front page document, only while it exists, is a page and is published."
  @spec front_page() :: Document.t() | nil
  def front_page do
    case front_page_uuid() do
      nil ->
        nil

      uuid ->
        case get_document(uuid) do
          %Document{kind: "page", published: published} = doc when not is_nil(published) -> doc
          _ -> nil
        end
    end
  end

  # ── helpers ─────────────────────────────────────────────────────────

  @doc "A slug from a title: lower-case ASCII words joined by hyphens."
  @spec slugify(term()) :: String.t()
  def slugify(title) when is_binary(title) do
    title
    |> String.normalize(:nfd)
    |> String.replace(~r/[^\x00-\x7F]/u, "")
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
    |> String.slice(0, 160)
    |> String.trim("-")
  end

  def slugify(_title), do: ""

  defp stringify(attrs) when is_map(attrs) do
    Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
  end

  defp log(action, doc, actor_uuid, metadata \\ %{}) do
    PhoenixKit.Activity.log("visual_builder", action,
      actor_uuid: actor_uuid,
      resource_type: "visual_builder_document",
      resource_uuid: doc.uuid,
      metadata: Map.merge(%{"title" => doc.title, "slug" => doc.slug}, metadata)
    )
  rescue
    e -> Logger.warning("[VisualBuilder] activity log failed: #{Exception.message(e)}")
  end
end
