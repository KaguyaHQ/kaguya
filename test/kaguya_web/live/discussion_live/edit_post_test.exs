defmodule KaguyaWeb.DiscussionLive.EditPostTest do
  use KaguyaWeb.ConnCase, async: false

  alias Kaguya.Discussions
  alias Kaguya.Discussions.Post
  alias Kaguya.Repo
  alias Kaguya.Test.UserFixtures

  test "the author can edit the body after others replied, with the title locked", %{conn: conn} do
    author = UserFixtures.insert_user!()
    replier = UserFixtures.insert_user!()

    {:ok, post} =
      Discussions.create_post(author.id, %{
        title: "Locked title",
        content: "Original body",
        category_type: :general
      })

    {:ok, _} =
      Discussions.create_comment(%{post_id: post.id, user_id: replier.id, content: "A reply"})

    post = Repo.get!(Post, post.id)
    conn = Plug.Test.init_test_session(conn, %{"current_user_id" => author.id})
    {:ok, view, _html} = live(conn, ~p"/discussions/p/#{post.short_id}/#{post.slug}")

    render_click(view, "start_edit_post")
    assert has_element?(view, "#edit-post-title[disabled]")

    # form/3 leaves out the disabled title, as a browser does.
    view
    |> form("#edit-post-form", %{"content" => "Edited body"})
    |> render_submit()

    updated = Repo.get!(Post, post.id)
    assert updated.content == "Edited body"
    assert updated.title == "Locked title"
    refute has_element?(view, "#edit-post-dialog [role=alert]")
  end

  test "a failed removal shows its error in the removal dialog", %{conn: conn} do
    author = UserFixtures.insert_user!()

    mod =
      UserFixtures.insert_user!()
      |> Ecto.Changeset.change(%{mod_discussions: true})
      |> Repo.update!()

    {:ok, post} =
      Discussions.create_post(author.id, %{
        title: "To be removed",
        content: "Body",
        category_type: :general
      })

    post = Repo.get!(Post, post.id)
    conn = Plug.Test.init_test_session(conn, %{"current_user_id" => mod.id})
    {:ok, view, _html} = live(conn, ~p"/discussions/p/#{post.short_id}/#{post.slug}")

    render_click(view, "start_hide_post")

    # The author deletes the post while the moderator is filling in the dialog.
    post
    |> Ecto.Changeset.change(deleted_at: DateTime.utc_now() |> DateTime.truncate(:second))
    |> Repo.update!()

    view
    |> form("#removal-reason-dialog-form", %{"reason" => "spam", "message" => "No spam."})
    |> render_submit()

    assert has_element?(view, "#removal-reason-dialog-error", "deleted")
  end
end
