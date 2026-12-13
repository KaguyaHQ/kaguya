defmodule KaguyaWeb.CommentsComponentTest do
  use KaguyaWeb.ConnCase, async: false

  import Ecto.Query

  alias Kaguya.Lists
  alias Kaguya.Lists.{List, ListComment, ListCommentLike}
  alias Kaguya.Repo
  alias Kaguya.Reports.Report
  alias Kaguya.Test.UserFixtures
  alias KaguyaWeb.Comments.ListAdapter

  defmodule TestLive do
    use KaguyaWeb, :live_view

    alias Kaguya.Users
    alias KaguyaWeb.Comments.ListAdapter
    alias KaguyaWeb.CommentsComponent

    @impl true
    def mount(_params, session, socket) do
      current_user =
        case Map.get(session, "current_user_id") do
          nil -> nil
          user_id -> Users.get_user(user_id) |> elem(1)
        end

      {:ok,
       assign(socket,
         list_id: Map.fetch!(session, "list_id"),
         current_user: current_user
       )}
    end

    @impl true
    def render(assigns) do
      ~H"""
      <.live_component
        module={CommentsComponent}
        id="comments"
        adapter={ListAdapter}
        resource_id={@list_id}
        current_user={@current_user}
      />
      """
    end
  end

  test "creates top-level comments and replies through the list adapter", %{conn: conn} do
    user = UserFixtures.insert_user!(username: "commenter")
    list = insert_list!(user, "Commentable")

    {:ok, view, html} =
      live_isolated(conn, TestLive,
        session: %{"list_id" => list.id, "current_user_id" => user.id}
      )

    refute html =~ "No comments yet."

    html =
      render_submit(element(view, "#comments-top-form"), %{"content" => "Hello from LiveView"})

    assert html =~ "Hello from LiveView"

    # The composer pushes a reset event after success so the textarea clears
    # client-side via the MarkdownEditor hook. Mirrors what Next.js does after
    # a successful mutation.
    assert_push_event(view, "kaguya:markdown-editor-set", %{
      id: "comments-top-form",
      content: ""
    })

    parent = Repo.one!(from(c in ListComment, where: c.list_id == ^list.id))

    render_click(element(view, "#comment-#{parent.id}-reply"))

    html =
      render_submit(element(view, "#comment-#{parent.id}-reply-form"), %{
        "content" => "A nested reply"
      })

    reply = Repo.get_by!(ListComment, parent_comment_id: parent.id)
    assert reply.content == "A nested reply"
    assert html =~ "A nested reply"
  end

  test "deep replies can expand, collapse, and stay expanded after patches", %{conn: conn} do
    user = UserFixtures.insert_user!()
    list = insert_list!(user, "Deep thread")

    comments =
      Enum.reduce(0..7, [], fn depth, comments ->
        comment =
          %ListComment{}
          |> ListComment.changeset(%{
            list_id: list.id,
            user_id: user.id,
            parent_comment_id: if(comments == [], do: nil, else: hd(comments).id),
            content: "Reply at depth #{depth}"
          })
          |> Repo.insert!()

        [comment | comments]
      end)
      |> Enum.reverse()

    {:ok, view, _html} =
      live_isolated(conn, TestLive, session: %{"list_id" => list.id})

    for depth <- 3..6 do
      parent = Enum.at(comments, depth)
      child = Enum.at(comments, depth + 1)
      thread = "#comment-thread-#{parent.id}"
      toggle = "#{thread} > button[data-comment-trunk]"
      label = "#comment-thread-#{parent.id}-last-branch > button"

      assert has_element?(view, "#{toggle}[aria-label='Expand replies']")
      refute has_element?(view, "#comment-#{child.id}")

      render_click(element(view, label))
      assert has_element?(view, "#comment-#{child.id}")
      assert has_element?(view, "#{toggle}[aria-label='Collapse replies']")

      render_click(element(view, toggle))
      refute has_element?(view, "#comment-#{child.id}")

      render_click(element(view, toggle))
      assert has_element?(view, "#comment-#{child.id}")
    end

    root = hd(comments)
    root_toggle = "#comment-thread-#{root.id} > button[data-comment-trunk]"
    render_click(element(view, root_toggle))
    refute has_element?(view, "#comment-#{Enum.at(comments, -1).id}")
    render_click(element(view, root_toggle))
    assert has_element?(view, "#comment-#{Enum.at(comments, -1).id}")

    Phoenix.LiveView.send_update(view.pid, KaguyaWeb.CommentsComponent,
      id: "comments",
      locked: true
    )

    render(view)
    assert has_element?(view, "#comment-#{Enum.at(comments, -1).id}")
  end

  test "quotes end at blank lines after creating and editing comments", %{conn: conn} do
    user = UserFixtures.insert_user!(username: "quote_author")
    list = insert_list!(user, "Quoted comments")

    {:ok, view, _html} =
      live_isolated(conn, TestLive,
        session: %{"list_id" => list.id, "current_user_id" => user.id}
      )

    render_submit(element(view, "#comments-top-form"), %{
      "content" => "intro\n\n> quoted\n\nlmao"
    })

    comment = Repo.one!(from(c in ListComment, where: c.list_id == ^list.id))
    body = "#comment-#{comment.id} .comment-content"

    assert has_element?(view, "#{body} blockquote", "quoted")
    refute has_element?(view, "#{body} blockquote", "lmao")
    assert has_element?(view, "#{body} blockquote + p", "lmao")

    Phoenix.LiveView.send_update(view.pid, KaguyaWeb.CommentsComponent,
      id: "comments",
      editing_id: comment.id
    )

    render(view)

    render_submit(element(view, "#comment-#{comment.id}-edit-form"), %{
      "content" => "> updated quote\n\nafter editing"
    })

    assert has_element?(view, "#{body} blockquote", "updated quote")
    refute has_element?(view, "#{body} blockquote", "after editing")
    assert has_element?(view, "#{body} blockquote + p", "after editing")
  end

  test "failed comment submit leaves the textarea content alone (no clear event)", %{conn: conn} do
    # Unauthenticated session ⇒ adapter returns :unauthenticated.
    user = UserFixtures.insert_user!(username: "unauth_failtest")
    list = insert_list!(user, "FailComposer")

    {:ok, view, _html} =
      live_isolated(conn, TestLive, session: %{"list_id" => list.id, "current_user_id" => nil})

    html =
      render_submit(element(view, "#comments-top-form"), %{"content" => "Should not persist"})

    # No clear event — the textarea keeps the user's text so they can fix
    # the issue and retry without losing it.
    refute_push_event(view, "kaguya:markdown-editor-set", %{})
    assert html =~ "Sign in"
  end

  test "edits own comments and toggles likes", %{conn: conn} do
    author = UserFixtures.insert_user!(username: "author")
    liker = UserFixtures.insert_user!(username: "liker")
    list = insert_list!(author, "Editable")

    {:ok, comment} =
      Lists.create_list_comment(%{list_id: list.id, user_id: liker.id, content: "Original text"})

    {:ok, view, _html} =
      live_isolated(conn, TestLive,
        session: %{"list_id" => list.id, "current_user_id" => liker.id}
      )

    Phoenix.LiveView.send_update(view.pid, KaguyaWeb.CommentsComponent,
      id: "comments",
      editing_id: comment.id
    )

    render(view)

    html =
      render_submit(element(view, "#comment-#{comment.id}-edit-form"), %{
        "content" => "Edited text"
      })

    assert html =~ "Edited text"
    assert Repo.get!(ListComment, comment.id).is_edited

    html = render_click(element(view, "#comment-#{comment.id}-like"))
    assert html =~ "1"

    assert Repo.exists?(
             from(l in ListCommentLike,
               where: l.vn_list_comment_id == ^comment.id and l.user_id == ^liker.id
             )
           )

    render_click(element(view, "#comment-#{comment.id}-like"))

    refute Repo.exists?(
             from(l in ListCommentLike,
               where: l.vn_list_comment_id == ^comment.id and l.user_id == ^liker.id
             )
           )

    Phoenix.LiveView.send_update(view.pid, KaguyaWeb.CommentsComponent,
      id: "comments",
      pending_delete_id: comment.id
    )

    html = render(view)

    assert html =~ ~s(id="delete-comment-dialog-#{comment.id}")
    assert has_element?(view, "dialog#delete-comment-dialog-#{comment.id}[data-on-close]")
    assert has_element?(view, "#delete-comment-dialog-#{comment.id} [data-dialog-close]")

    html = view |> with_target("#comments") |> render_click("cancel_delete_comment")
    refute html =~ ~s(id="delete-comment-dialog-#{comment.id}")
    assert Repo.get!(ListComment, comment.id)
  end

  test "moderators can hide and unhide comments without losing the thread", %{conn: conn} do
    author = UserFixtures.insert_user!(username: "author")
    moderator = UserFixtures.insert_user!(username: "mod") |> promote_list_moderator()
    list = insert_list!(author, "Moderated")

    {:ok, comment} =
      Lists.create_list_comment(%{
        list_id: list.id,
        user_id: author.id,
        content: "Needs moderation"
      })

    {:ok, view, _html} =
      live_isolated(conn, TestLive,
        session: %{"list_id" => list.id, "current_user_id" => moderator.id}
      )

    assert {:ok, _count} = ListAdapter.hide(comment.id, moderator, %{})

    Phoenix.LiveView.send_update(view.pid, KaguyaWeb.CommentsComponent, id: "comments")

    html = render(view)

    assert html =~ "hidden"
    refute is_nil(Repo.get!(ListComment, comment.id).hidden_at)

    assert {:ok, _count} = ListAdapter.unhide(comment.id, moderator)

    assert is_nil(Repo.get!(ListComment, comment.id).hidden_at)
  end

  test "signed-in non-owners can report comments through the shared action menu", %{conn: conn} do
    author = UserFixtures.insert_user!(username: "author")
    reporter = UserFixtures.insert_user!(username: "reporter")
    list = insert_list!(author, "Reportable")

    {:ok, comment} =
      Lists.create_list_comment(%{
        list_id: list.id,
        user_id: author.id,
        content: "Needs review"
      })

    {:ok, view, html} =
      live_isolated(conn, TestLive,
        session: %{"list_id" => list.id, "current_user_id" => reporter.id}
      )

    assert html =~ "Report"

    Phoenix.LiveView.send_update(view.pid, KaguyaWeb.CommentsComponent,
      id: "comments",
      pending_report_id: comment.id
    )

    html = render(view)

    assert html =~ "Report Comment"
    assert html =~ ~s(id="report-comment-dialog-#{comment.id}")
    assert has_element?(view, "dialog#report-comment-dialog-#{comment.id}[data-on-close]")
    assert has_element?(view, "#report-comment-dialog-#{comment.id} [data-dialog-initial-focus]")

    html =
      render_submit(element(view, "#report-comment-form"), %{
        "category" => "spoilers",
        "reason" => "Unmarked ending spoiler",
        "message" => "Mentions the ending plainly."
      })

    assert html =~ "Report submitted successfully."

    report =
      Repo.get_by!(Report,
        reporter_id: reporter.id,
        entity_type: "list_comment",
        entity_id: comment.id
      )

    assert report.category == "spoilers"
    assert report.reason == "Unmarked ending spoiler"
    assert report.message == "Mentions the ending plainly."
  end

  test "list adapter renders safe comment markdown and never raw html", %{conn: conn} do
    user = UserFixtures.insert_user!(username: "safe")
    list = insert_list!(user, "Safe text")

    {:ok, _comment} =
      ListAdapter.create(list.id, user, %{
        content:
          "**bold** *italic* ~~gone~~ `code`\n[Kaguya](/lists) ||secret|| [bad](javascript:alert(1)) <script>alert(1)</script>\nhttps://example.test/path",
        parent_comment_id: nil
      })

    {:ok, _view, html} =
      live_isolated(conn, TestLive,
        session: %{"list_id" => list.id, "current_user_id" => user.id}
      )

    assert html =~ "<strong>"
    assert html =~ "bold"
    assert html =~ "<em>"
    assert html =~ "italic"
    assert html =~ "<del>"
    assert html =~ "gone"
    assert html =~ "<code"
    assert html =~ ~s(href="/lists")
    assert html =~ ~s(data-spoiler)
    assert html =~ "secret"
    assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    assert html =~ ~s(href="https://example.test/path")
    refute html =~ ~s(href="javascript:alert)
    refute html =~ "<script>alert"
  end

  defp insert_list!(user, name) do
    %List{}
    |> List.create_changeset(
      %{
        user_id: user.id,
        name: "#{name} #{System.unique_integer([:positive])}",
        is_public: true
      },
      "vn"
    )
    |> Repo.insert!()
  end

  defp promote_list_moderator(user) do
    Repo.update_all(from(u in Kaguya.Users.User, where: u.id == ^user.id), set: [mod_lists: true])
    Repo.get!(Kaguya.Users.User, user.id)
  end
end
