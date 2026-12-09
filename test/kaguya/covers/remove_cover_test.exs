defmodule Kaguya.Covers.RemoveCoverTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias Kaguya.Covers
  alias Kaguya.Covers.ImageLike
  alias Kaguya.Repo
  alias Kaguya.Test.UserFixtures
  alias Kaguya.VisualNovels.{Image, VisualNovel}

  # Every variant exists; the archived original does not. Calls run in the
  # test process, so deletions are observable as messages.
  defmodule FakeStorage do
    def exists?(key), do: not String.starts_with?(key, "archive/")

    def delete(key) do
      send(self(), {:deleted, key})
      :ok
    end
  end

  setup do
    :ok = Sandbox.checkout(Repo)
    vn = insert_vn!()

    purge = fn urls ->
      send(self(), {:purged, urls})
      :ok
    end

    %{vn: vn, purge: purge}
  end

  test "dry run reports the plan and changes nothing", %{vn: vn, purge: purge} do
    cover = insert_cover!(vn, primary: true)

    assert {:ok, report} = Covers.remove_cover(cover.id, storage: FakeStorage, purge: purge)

    assert report.dry_run
    assert report.primary?
    assert report.replacement == nil
    assert length(report.purge_urls) == 4
    assert report.objects["archive/visual_novels/covers/#{cover.id}"] == false
    assert Repo.get(Image, cover.id)
    assert Repo.get!(VisualNovel, vn.id).primary_image_id == cover.id
    refute_received {:deleted, _}
    refute_received {:purged, _}
  end

  test "removing the only cover leaves the VN without one", %{vn: vn, purge: purge} do
    cover = insert_cover!(vn, primary: true, nsfw: true)
    like!(cover)

    assert {:ok, result} =
             Covers.remove_cover(cover.id, dry_run: false, storage: FakeStorage, purge: purge)

    refute result.dry_run
    refute Repo.get(Image, cover.id)
    refute Repo.get_by(ImageLike, vn_image_id: cover.id)

    vn = Repo.get!(VisualNovel, vn.id)
    assert vn.primary_image_id == nil
    refute vn.is_image_nsfw

    variant_keys =
      Enum.filter(Map.keys(result.objects), &String.starts_with?(&1, "visual_novels/"))

    assert length(variant_keys) == 4
    for key <- variant_keys, do: assert_received({:deleted, ^key})
    refute_received {:deleted, "archive/" <> _}
    assert_received {:purged, urls}
    assert urls == result.purge_urls
  end

  test "removing a pinned primary promotes the most liked remaining cover and unpins", %{
    vn: vn,
    purge: purge
  } do
    cover = insert_cover!(vn, primary: true)

    Repo.update_all(from(v in VisualNovel, where: v.id == ^vn.id),
      set: [is_cover_pinned: true]
    )

    _less_liked = insert_cover!(vn, likes_count: 1)
    most_liked = insert_cover!(vn, likes_count: 5, suggestive: true)

    assert {:ok, _} =
             Covers.remove_cover(cover.id, dry_run: false, storage: FakeStorage, purge: purge)

    vn = Repo.get!(VisualNovel, vn.id)
    assert vn.primary_image_id == most_liked.id
    assert vn.is_image_suggestive
    refute vn.is_cover_pinned
  end

  test "removing a non-primary cover keeps the VN's cover", %{vn: vn, purge: purge} do
    primary = insert_cover!(vn, primary: true)
    alt = insert_cover!(vn)

    assert {:ok, %{primary?: false}} =
             Covers.remove_cover(alt.id, dry_run: false, storage: FakeStorage, purge: purge)

    assert Repo.get!(VisualNovel, vn.id).primary_image_id == primary.id
    refute Repo.get(Image, alt.id)
  end

  test "a failed purge is reported as incomplete after the removal", %{vn: vn} do
    cover = insert_cover!(vn, primary: true)

    assert {:error, {:incomplete, result}} =
             Covers.remove_cover(cover.id,
               dry_run: false,
               storage: FakeStorage,
               purge: fn _ -> {:error, :not_configured} end
             )

    assert result.purge == {:error, :not_configured}
    refute Repo.get(Image, cover.id)
  end

  test "unknown and malformed ids are rejected" do
    assert {:error, :not_found} = Covers.remove_cover(Ecto.UUID.generate())
    assert {:error, :invalid_id} = Covers.remove_cover("not-a-uuid")
  end

  defp insert_vn! do
    %VisualNovel{}
    |> VisualNovel.changeset(%{
      title: "Cover removal VN #{System.unique_integer([:positive])}",
      original_language: "en",
      title_category: :vn
    })
    |> Repo.insert!()
  end

  defp insert_cover!(vn, opts \\ []) do
    cover =
      Repo.insert!(%Image{
        id: Ecto.UUID.generate(),
        visual_novel_id: vn.id,
        vndb_cv_id: "cv#{System.unique_integer([:positive])}",
        likes_count: Keyword.get(opts, :likes_count, 0),
        is_image_nsfw: Keyword.get(opts, :nsfw, false),
        is_image_suggestive: Keyword.get(opts, :suggestive, false)
      })

    if opts[:primary] do
      Repo.update_all(from(v in VisualNovel, where: v.id == ^vn.id),
        set: [
          primary_image_id: cover.id,
          is_image_nsfw: cover.is_image_nsfw,
          is_image_suggestive: cover.is_image_suggestive
        ]
      )
    end

    cover
  end

  defp like!(cover) do
    user = UserFixtures.insert_user!()
    Repo.insert!(%ImageLike{user_id: user.id, vn_image_id: cover.id})
  end
end
