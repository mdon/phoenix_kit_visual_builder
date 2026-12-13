defmodule PhoenixKitVisualBuilder.DocumentsTest do
  use PhoenixKitVisualBuilder.DataCase, async: true

  alias PhoenixKitVisualBuilder.Documents
  alias PhoenixKitVisualBuilder.Migrations
  alias PhoenixKitVisualBuilder.Tree

  test "the migration chain is installed and marked" do
    assert Migrations.migrated_version_runtime() == Migrations.current_version()
  end

  test "create from the starter template, with a slug from the title" do
    {:ok, doc} = Documents.create_document(%{"title" => "Über Uns – Team!"})
    assert doc.slug == "uber-uns-team"
    assert doc.draft_revision == 1
    assert doc.published == nil
    assert length(doc.draft["root"]["children"]) == 2
    assert_activity_logged("visual_builder.document_created", resource_uuid: doc.uuid)
  end

  test "blank template, slug validation and uniqueness" do
    {:ok, doc} =
      Documents.create_document(%{"title" => "A", "slug" => "same", "template" => "blank"})

    assert doc.draft["root"]["children"] == []

    assert {:error, changeset} = Documents.create_document(%{"title" => "B", "slug" => "same"})
    assert %{slug: [_]} = errors_on(changeset)

    assert {:error, changeset} = Documents.create_document(%{"title" => "C", "slug" => "Not ok!"})
    assert %{slug: [_]} = errors_on(changeset)
  end

  test "save_draft refuses a stale revision" do
    {:ok, doc} = Documents.create_document(%{"title" => "Stale"})
    {:ok, tree, _} = Tree.insert(doc.draft, "paragraph", doc.draft["root"]["id"], :inside)

    assert {:ok, 2} = Documents.save_draft(doc.uuid, tree, 1)
    assert {:error, :stale} = Documents.save_draft(doc.uuid, tree, 1)
    assert {:ok, 3} = Documents.save_draft(doc.uuid, tree, 2)
    assert {:error, :not_found} = Documents.save_draft(Ecto.UUID.generate(), tree, 1)
  end

  test "what is saved is normalized" do
    {:ok, doc} = Documents.create_document(%{"title" => "Dirty", "template" => "blank"})
    dirty = put_in(doc.draft, ["root", "styles"], %{"base" => %{"color" => "red;}"}})
    {:ok, _} = Documents.save_draft(doc.uuid, dirty, 1)
    assert Documents.get_document(doc.uuid).draft["root"]["styles"] == %{}
  end

  test "publish copies only the revision the publisher saw" do
    {:ok, doc} = Documents.create_document(%{"title" => "Pub"})
    assert {:error, :stale} = Documents.publish(doc.uuid, 7)
    {:ok, published} = Documents.publish(doc.uuid, 1)
    assert published.published == doc.draft
    assert published.published_revision == 1
    assert Documents.get_published_by_slug(doc.slug).uuid == doc.uuid

    {:ok, tree, _} = Tree.insert(doc.draft, "paragraph", doc.draft["root"]["id"], :inside)
    {:ok, 2} = Documents.save_draft(doc.uuid, tree, 1)
    assert Documents.get_document(doc.uuid).published == doc.draft

    {:ok, unpublished} = Documents.unpublish(published)
    assert unpublished.published == nil
    assert Documents.get_published_by_slug(doc.slug) == nil
  end

  test "front page: only while published; deleting it clears the setting" do
    {:ok, doc} = Documents.create_document(%{"title" => "Home"})
    :ok = Documents.set_front_page(doc.uuid)
    assert Documents.front_page_uuid() == doc.uuid
    assert Documents.front_page() == nil

    {:ok, _} = Documents.publish(doc.uuid, 1)
    assert Documents.front_page().uuid == doc.uuid

    {:ok, _} = Documents.delete_document(Documents.get_document(doc.uuid))
    assert Documents.front_page_uuid() == nil
  end

  test "get_document tolerates garbage" do
    assert Documents.get_document("not-a-uuid") == nil
    assert Documents.get_document(nil) == nil
    assert Documents.get_published_by_slug(nil) == nil
  end
end
