defmodule KaguyaWeb.VNLive.ShowTest do
  use KaguyaWeb.ConnCase, async: false

  alias Kaguya.Repo
  alias Kaguya.Characters.{Character, VNCharacter}
  alias Kaguya.Discussions
  alias Kaguya.Lists
  alias Kaguya.Lists.List, as: VnList
  alias Kaguya.Producers.{Producer, VNProducer}
  alias Kaguya.Releases.Release
  alias Kaguya.Reviews
  alias Kaguya.Reviews.Ratings
  alias Kaguya.Reviews.Review
  alias Kaguya.Shelves.ReadingStatus
  alias Kaguya.Shelves
  alias Kaguya.Social
  alias Kaguya.Tags.Tag
  alias Kaguya.VisualNovels.VisualNovel
  alias Kaguya.VisualNovels.VNTag
  alias Kaguya.VNTags.VNTagVote
  alias Kaguya.Test.UserFixtures

  # The VN-page core is cached per VN (`:vn_page_cache`). Clear it between
  # tests so a payload assembled in one test never serves another.
  setup do
    Cachex.clear(:vn_page_cache)
    :ok
  end

  test "the screenshot strip is in the first HTML, with the first row loading eagerly", %{
    conn: conn
  } do
    vn = Repo.insert!(%VisualNovel{title: "Strip VN", slug: "strip-vn", aliases: []})

    shots =
      for _ <- 1..8 do
        Repo.insert!(%Kaguya.Screenshots.Screenshot{
          id: Ecto.UUID.generate(),
          visual_novel_id: vn.id,
          is_nsfw: false,
          is_brutal: false,
          s3_key: "visual_novels/screenshots/#{Ecto.UUID.generate()}"
        })
      end

    # GET is the static render, before any websocket connects.
    html = conn |> get(~p"/vn/#{vn.slug}") |> html_response(200)
    doc = LazyHTML.from_document(html)

    strip = LazyHTML.query(doc, "#desktop-screenshot-preview img")
    assert Enum.count(strip) == length(shots)

    assert strip |> LazyHTML.attribute("loading") ==
             List.duplicate("eager", 6) ++ List.duplicate("lazy", 2)
  end

  test "a cover change shows on a cached VN page right away", %{conn: conn} do
    vn = Repo.insert!(%VisualNovel{title: "Cached Cover", slug: "cached-cover", aliases: []})

    [first, second] =
      for _ <- 1..2,
          do:
            Repo.insert!(%Kaguya.VisualNovels.Image{
              id: Ecto.UUID.generate(),
              visual_novel_id: vn.id
            })

    {:ok, true} = Kaguya.Covers.set_primary_cover(vn.id, first.id)
    assert conn |> get(~p"/vn/#{vn.slug}") |> html_response(200) =~ first.id

    {:ok, true} = Kaguya.Covers.set_primary_cover(vn.id, second.id)
    html = conn |> get(~p"/vn/#{vn.slug}") |> html_response(200)
    assert html =~ second.id
    refute html =~ first.id
  end

  test "quote search, attribution, and author editing preserve the quote", %{conn: conn} do
    user = UserFixtures.insert_user!()

    vn =
      Repo.insert!(
        VisualNovel.changeset(%VisualNovel{}, %{title: "Quote flow", slug: "quote-flow"})
      )

    character = Repo.insert!(Character.changeset(%Character{}, %{name: "Makise Kurisu"}))

    Repo.insert!(
      VNCharacter.changeset(%VNCharacter{}, %{
        visual_novel_id: vn.id,
        character_id: character.id,
        role: :main
      })
    )

    conn = Plug.Test.init_test_session(conn, %{current_user_id: user.id})
    {:ok, view, _} = live_and_wait(conn, ~p"/vn/#{vn.slug}/quotes")
    render_click(view, "open_quote_dialog")

    view
    |> form("#quote-form",
      quote: %{text: "A quote to remember", character_id: "", character_query: "KURISU mak"}
    )
    |> render_change()

    assert has_element?(view, "#quote-character-#{character.id}")

    view
    |> form("#quote-form",
      quote: %{text: "A quote to remember", character_id: "", character_query: "nobody"}
    )
    |> render_change()

    refute has_element?(view, "#quote-character-#{character.id}")
    assert has_element?(view, "#quote-text", "A quote to remember")

    view
    |> form("#quote-form", quote: %{text: "A quote to remember", character_id: ""})
    |> render_submit()

    quote = Repo.get_by!(Kaguya.Characters.Quote, visual_novel_id: vn.id)
    view |> element("#desktop-edit-quote-#{quote.id}") |> render_click()
    assert has_element?(view, "#quote-dialog-title", "Edit quote")
    assert has_element?(view, "#quote-text", "A quote to remember")
    view |> element("#quote-character-#{character.id}") |> render_click()
    assert has_element?(view, "#quote-character-id[value='#{character.id}']")

    view
    |> form("#quote-form", quote: %{text: "An edited quote", character_id: character.id})
    |> render_submit()

    refute has_element?(view, "#quote-dialog")
    assert has_element?(view, "[id$='quote-#{quote.id}']", "An edited quote")
    assert has_element?(view, "[id$='quote-#{quote.id}']", "Makise Kurisu")
    assert Repo.get!(Kaguya.Characters.Quote, quote.id).created_by == user.id

    other = UserFixtures.insert_user!()

    {:ok, other_view, _} =
      live_and_wait(
        Plug.Test.init_test_session(build_conn(), %{current_user_id: other.id}),
        ~p"/vn/#{vn.slug}/quotes"
      )

    refute has_element?(other_view, "[id$='edit-quote-#{quote.id}']")
    render_click(other_view, "edit_quote", %{"quote-id" => to_string(quote.id)})
    refute has_element?(other_view, "#quote-dialog")
  end

  test "status summary shows saved dates and edits them without a review", %{conn: conn} do
    user = UserFixtures.insert_user!()

    vn =
      Repo.insert!(
        VisualNovel.changeset(%VisualNovel{}, %{title: "Status summary", slug: "status-summary"})
      )

    conn = Plug.Test.init_test_session(conn, %{current_user_id: user.id})
    {:ok, view, _} = live_and_wait(conn, ~p"/vn/#{vn.slug}")
    render_click(view, "set_status", %{"status" => "CURRENTLY_READING"})
    assert has_element?(view, "#sidebar-reading-summary", "Currently reading")
    assert has_element?(view, "#sidebar-reading-summary time[datetime='#{Date.utc_today()}']")
    yesterday = Date.add(Date.utc_today(), -1)
    view |> element("#sidebar-reading-summary-dates-trigger") |> render_click()
    assert has_element?(view, "#reading-dates-dialog")

    view
    |> element("button[phx-click=set_reading_date_today][phx-value-field=date_finished]")
    |> render_click()

    assert has_element?(view, "#dates_date_finished[value='#{Date.utc_today()}']")
    assert has_element?(view, "#dates_date_started[value='#{Date.utc_today()}']")

    assert is_nil(
             Repo.get_by!(ReadingStatus, user_id: user.id, visual_novel_id: vn.id).date_finished
           )

    params = %{"date_started" => Date.to_iso8601(yesterday), "date_finished" => ""}
    view |> form("#reading-dates-form", dates: params) |> render_change()

    assert Repo.get_by!(ReadingStatus, user_id: user.id, visual_novel_id: vn.id).date_started ==
             Date.utc_today()

    render_click(view, "close_reading_dates")
    refute has_element?(view, "#reading-dates-dialog")
    view |> element("#sidebar-reading-summary-dates-trigger") |> render_click()
    assert has_element?(view, "#dates_date_started[value='#{Date.utc_today()}']")
    view |> form("#reading-dates-form", dates: params) |> render_submit()
    refute has_element?(view, "#reading-dates-dialog")

    assert has_element?(view, "#sidebar-reading-summary time[datetime='#{yesterday}']")

    assert Repo.get_by!(ReadingStatus, user_id: user.id, visual_novel_id: vn.id).date_started ==
             yesterday

    view |> element("#sidebar-reading-summary-dates-trigger") |> render_click()

    bad = %{
      "date_started" => Date.to_iso8601(Date.utc_today()),
      "date_finished" => Date.to_iso8601(yesterday)
    }

    view |> form("#reading-dates-form", dates: bad) |> render_submit()
    assert has_element?(view, "#reading-dates-error", "Finished must be on or after Started")

    assert Repo.get_by!(ReadingStatus, user_id: user.id, visual_novel_id: vn.id).date_started ==
             yesterday

    render_submit(view, "save_reading_dates", %{
      "dates" => %{"date_started" => "invalid", "date_finished" => ""}
    })

    assert has_element?(view, "#reading-dates-error", "Enter a valid date")

    render_submit(view, "save_reading_dates", %{
      "dates" => %{
        "date_started" => Date.to_iso8601(Date.add(Date.utc_today(), 1)),
        "date_finished" => ""
      }
    })

    assert has_element?(view, "#reading-dates-error", "cannot be in the future")

    same_day = %{
      "date_started" => Date.to_iso8601(yesterday),
      "date_finished" => Date.to_iso8601(yesterday)
    }

    view |> form("#reading-dates-form", dates: same_day) |> render_submit()
    saved = Repo.get_by!(ReadingStatus, user_id: user.id, visual_novel_id: vn.id)
    assert saved.date_started == saved.date_finished
    assert has_element?(view, "#sidebar-reading-summary-dates-trigger", "Started")
    assert has_element?(view, "#sidebar-reading-summary-dates-trigger", "Finished")
    view |> element("#sidebar-reading-summary-dates-trigger") |> render_click()

    view
    |> element("button[aria-label='Clear finished']")
    |> render_click()

    assert has_element?(view, "#dates_date_started[value='#{yesterday}']")
    view |> form("#reading-dates-form") |> render_submit()

    assert is_nil(
             Repo.get_by!(ReadingStatus, user_id: user.id, visual_novel_id: vn.id).date_finished
           )

    render_click(view, "set_status", %{"status" => "ON_HOLD"})
    assert has_element?(view, "#sidebar-reading-summary", "Paused")
    {:ok, fresh, _} = live_and_wait(conn, ~p"/vn/#{vn.slug}")
    assert has_element?(fresh, "#sidebar-reading-summary", "Paused")
    assert has_element?(fresh, "#sidebar-reading-summary time[datetime='#{yesterday}']")
  end

  test "renders a VN page from direct contexts", %{conn: conn} do
    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Test VN",
        slug: "test-vn",
        description: "A" <> String.duplicate(" test visual novel description", 3)
      })
      |> Repo.insert!()

    {:ok, view, html} = live_and_wait(conn, ~p"/vn/#{vn.slug}")

    assert html =~ "Test VN"
    assert html =~ "Reviews"
    assert has_element?(view, "#recommendations", "No recommendations yet.")
    assert html =~ "Sign in"
  end

  test "media galleries are noindex,follow; main page and quotes stay indexable",
       %{conn: conn} do
    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Robots VN",
        slug: "robots-vn",
        description: "A short description for the robots test."
      })
      |> Repo.insert!()

    # Meta tags live in the document <head> (the layout), which is only present
    # in the static render — so assert against the HTTP response, not the
    # connected LiveView render.
    covers = conn |> get(~p"/vn/#{vn.slug}/covers") |> html_response(200)
    assert covers =~ ~s(<meta name="robots" content="noindex,follow")

    screenshots = conn |> get(~p"/vn/#{vn.slug}/screenshots") |> html_response(200)
    assert screenshots =~ ~s(<meta name="robots" content="noindex,follow")

    main = conn |> get(~p"/vn/#{vn.slug}") |> html_response(200)
    refute main =~ ~s(name="robots" content="noindex)

    quotes = conn |> get(~p"/vn/#{vn.slug}/quotes") |> html_response(200)
    refute quotes =~ ~s(name="robots" content="noindex)
  end

  test "renders developer producer links and hides publishers when developers exist", %{
    conn: conn
  } do
    suffix = System.unique_integer([:positive])

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Developer Link Test",
        slug: "developer-link-test-#{suffix}",
        description: "A" <> String.duplicate(" developer link visual novel description", 3)
      })
      |> Repo.insert!()

    developer =
      %Producer{}
      |> Producer.changeset(%{
        name: "Linked Developer #{suffix}",
        slug: "linked-developer-#{suffix}"
      })
      |> Repo.insert!()

    publisher =
      %Producer{}
      |> Producer.changeset(%{
        name: "Hidden Publisher #{suffix}",
        slug: "hidden-publisher-#{suffix}"
      })
      |> Repo.insert!()

    %VNProducer{}
    |> VNProducer.changeset(%{
      visual_novel_id: vn.id,
      producer_id: developer.id,
      role: "developer"
    })
    |> Repo.insert!()

    %VNProducer{}
    |> VNProducer.changeset(%{
      visual_novel_id: vn.id,
      producer_id: publisher.id,
      role: "publisher"
    })
    |> Repo.insert!()

    {:ok, _view, html} = live_and_wait(conn, ~p"/vn/#{vn.slug}")

    assert html =~ "Linked Developer #{suffix}"
    assert html =~ ~s(href="/developer/linked-developer-#{suffix}")
    refute html =~ ~s(href="/developer/hidden-publisher-#{suffix}")
  end

  test "shared auth prompt can set action-specific messages", %{conn: conn} do
    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Auth Prompt VN",
        slug: "auth-prompt-vn",
        description: "A" <> String.duplicate(" auth prompt visual novel description", 3)
      })
      |> Repo.insert!()

    {:ok, view, html} = live_and_wait(conn, ~p"/vn/#{vn.slug}")

    assert html =~ ~s(id="vn-auth-prompt")
    assert html =~ ~s(href="/login?redirectTo=%2Fvn%2Fauth-prompt-vn")

    html = render_click(view, "show_auth_prompt", %{"message" => "Sign in to like reviews"})

    assert html =~ "Sign in to like reviews"
  end

  test "signed-in users can view reviews from followed users", %{conn: conn} do
    viewer = UserFixtures.insert_user!()
    friend = UserFixtures.insert_user!()

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Friend Review VN",
        slug: "friend-review-vn",
        description: "A" <> String.duplicate(" friend review visual novel description", 3)
      })
      |> Repo.insert!()

    assert {:ok, true} = Social.follow_user(viewer.id, friend.id)

    assert {:ok, review} =
             Reviews.create_review(friend.id, vn.id, %{
               content: "This friend review is long enough to satisfy the review validation."
             })

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => viewer.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    assert has_element?(view, "#friend-review-#{review.id}")
  end

  test "signed-in users can view activity from followed users", %{conn: conn} do
    viewer = UserFixtures.insert_user!()
    friend = UserFixtures.insert_user!(display_name: "Friend Activity User")

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Friend Activity VN",
        slug: "friend-activity-vn",
        description: "A" <> String.duplicate(" friend activity visual novel description", 3)
      })
      |> Repo.insert!()

    assert {:ok, true} = Social.follow_user(viewer.id, friend.id)
    assert {:ok, _status} = Shelves.set_reading_status(friend.id, vn.id, %{status: :read})
    assert {:ok, _rating} = Ratings.create_rating(friend.id, vn.id, 4.0)

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => viewer.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    assert has_element?(view, "#friend-activity-#{friend.id}")
    html = render(view)
    assert html =~ "Activity from Friends"
    assert html =~ "1 Read"
  end

  test "renders popular lists that contain the VN", %{conn: conn} do
    owner =
      UserFixtures.insert_user!(
        username: "popular_list_owner",
        display_name: "Popular List Owner"
      )

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Popular List VN",
        slug: "popular-list-vn",
        description: "A" <> String.duplicate(" popular list visual novel description", 3)
      })
      |> Repo.insert!()

    assert {:ok, list} =
             Lists.create_list(%{
               user_id: owner.id,
               name: "Popular VN Picks",
               description: "Public list that includes the VN.",
               vn_ids: [vn.id]
             })

    {:ok, view, _html} = live_and_wait(conn, ~p"/vn/#{vn.slug}")

    assert has_element?(view, "#popular-list-#{list.id}")
    html = render(view)
    assert html =~ "Popular VN Picks"
    assert html =~ "Popular List Owner"
    assert html =~ ~s(href="/@#{owner.username}/list/#{list.slug}")
  end

  test "list dialog shows private and public lists and saves VN membership", %{conn: conn} do
    user = UserFixtures.insert_user!(username: "list_dialog_owner")
    other_user = UserFixtures.insert_user!(username: "other_list_owner")

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "List Dialog VN",
        slug: "list-dialog-vn",
        description: "A visual novel used to test user-list membership."
      })
      |> Repo.insert!()

    other_vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Other List Dialog VN",
        slug: "other-list-dialog-vn",
        description: "A different visual novel used as an existing list item."
      })
      |> Repo.insert!()

    assert {:ok, private_list} =
             Lists.create_list(%{
               user_id: user.id,
               name: "Private Picks",
               is_public: false,
               vn_ids: [vn.id]
             })

    assert {:ok, public_list} =
             Lists.create_list(%{
               user_id: user.id,
               name: "Public Picks",
               is_public: true,
               vn_ids: [other_vn.id]
             })

    assert {:ok, other_private_list} =
             Lists.create_list(%{
               user_id: other_user.id,
               name: "Someone Else's Picks",
               is_public: false,
               vn_ids: [vn.id]
             })

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => user.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    render_click(view, "open_list_dialog")

    assert has_element?(view, "#list-dialog")
    assert has_element?(view, "#list-membership-#{private_list.id}")
    assert has_element?(view, "#list-membership-#{public_list.id}")
    refute has_element?(view, "#list-membership-#{other_private_list.id}")

    assert has_element?(view, "#list-membership-#{private_list.id} input[checked]")
    refute has_element?(view, "#list-membership-#{public_list.id} input[checked]")

    render_change(element(view, "#list-membership-form"), %{
      "lists" => %{"ids" => [public_list.id]}
    })

    refute has_element?(view, "#list-membership-#{private_list.id} input[checked]")
    assert has_element?(view, "#list-membership-#{public_list.id} input[checked]")

    render_submit(element(view, "#list-membership-form"), %{
      "lists" => %{"ids" => [public_list.id]}
    })

    refute has_element?(view, "#list-dialog")

    assert {:ok, memberships} = Lists.list_my_lists_with_membership(user.id, vn.id)
    refute Enum.find(memberships, &(&1.id == private_list.id)).contains_vn
    assert Enum.find(memberships, &(&1.id == public_list.id)).contains_vn
  end

  test "list dialog rejects list IDs not owned by the current user", %{conn: conn} do
    user = UserFixtures.insert_user!(username: "safe_list_owner")
    other_user = UserFixtures.insert_user!(username: "unsafe_list_owner")

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "List Ownership VN",
        slug: "list-ownership-vn",
        description: "A visual novel used to test list ownership checks."
      })
      |> Repo.insert!()

    other_vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Other List Ownership VN",
        slug: "other-list-ownership-vn",
        description: "A different visual novel used as an existing list item."
      })
      |> Repo.insert!()

    assert {:ok, owned_list} =
             Lists.create_list(%{
               user_id: user.id,
               name: "Owned Private Picks",
               is_public: false,
               vn_ids: [vn.id]
             })

    assert {:ok, other_list} =
             Lists.create_list(%{
               user_id: other_user.id,
               name: "Unowned Private Picks",
               is_public: false,
               vn_ids: [other_vn.id]
             })

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => user.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    render_click(view, "open_list_dialog")

    render_submit(element(view, "#list-membership-form"), %{
      "lists" => %{"ids" => [other_list.id]}
    })

    assert has_element?(view, "#list-dialog")

    assert {:ok, memberships} = Lists.list_my_lists_with_membership(user.id, vn.id)
    assert Enum.find(memberships, &(&1.id == owned_list.id)).contains_vn

    assert {:ok, [other_membership]} =
             Lists.list_my_lists_with_membership(other_user.id, vn.id)

    refute other_membership.contains_vn
  end

  test "quick-create makes a private user list containing the VN", %{conn: conn} do
    user = UserFixtures.insert_user!(username: "quick_list_owner")

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Quick List VN",
        slug: "quick-list-vn",
        description: "A visual novel used to test quick list creation."
      })
      |> Repo.insert!()

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => user.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    render_click(view, "open_list_dialog")

    render_submit(element(view, "#create-list-form"), %{
      "list" => %{"name" => "Quick Private Picks"}
    })

    list = Repo.get_by!(VnList, user_id: user.id, name: "Quick Private Picks")

    refute list.is_public
    assert has_element?(view, "#list-membership-#{list.id} input[checked]")

    assert {:ok, [membership]} = Lists.list_my_lists_with_membership(user.id, vn.id)
    assert membership.contains_vn
  end

  test "renders VN-scoped discussions", %{conn: conn} do
    author =
      UserFixtures.insert_user!(
        username: "vn_discussion_author",
        display_name: "VN Discussion Author"
      )

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Discussion Branch VN",
        slug: "discussion-branch-vn",
        description: "A" <> String.duplicate(" discussion branch visual novel description", 3)
      })
      |> Repo.insert!()

    assert {:ok, post} =
             Discussions.create_post(author.id, %{
               title: "A VN branch discussion",
               content: "Discussion content long enough for the VN scoped discussion fixture.",
               category_type: :visual_novel,
               entity_id: vn.id
             })

    {:ok, view, _html} = live_and_wait(conn, ~p"/vn/#{vn.slug}")

    assert has_element?(view, "#vn-discussion-#{post.id}")
    html = render(view)
    assert html =~ "A VN branch discussion"
    assert html =~ "VN Discussion Author"
    assert html =~ ~s(href="/vn/#{vn.slug}/discussions/#{post.short_id}")
  end

  test "review date picker clears a selected single date when clicked again", %{conn: conn} do
    user = UserFixtures.insert_user!()

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Review Date Toggle VN",
        slug: "review-date-toggle-vn",
        description: "A" <> String.duplicate(" review date toggle visual novel description", 3)
      })
      |> Repo.insert!()

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => user.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    html = render_click(view, "open_review_dialog")
    assert html =~ "Add dates"

    # The picker LiveComponent renders inside a server-gated disclosure panel
    # (`:if={@date_picker_open?}`) — the DOM is present in tests once toggled,
    # so we can drive the calendar directly. Shift back to Jan 2024 and click
    # 2 Jan.
    render_click(view, "toggle_review_date_picker")
    shift_picker_to(view, ~D[2024-01-01])

    render_click(element(view, "#review-date-range-picker button[phx-value-date='2024-01-02']"))
    html = render(view)

    assert html =~ ~s(name="review[date_finished]" value="2024-01-02")
    assert html =~ "2 Jan 2024"

    # Clicking the same day again clears the date.
    render_click(element(view, "#review-date-range-picker button[phx-value-date='2024-01-02']"))
    html = render(view)

    assert html =~ ~s(name="review[date_finished]" value="")
    assert html =~ "Add dates"
    refute html =~ "2 Jan 2024"
  end

  test "logging a read without touching the dates stamps today", %{conn: conn} do
    user = UserFixtures.insert_user!()
    vn = review_date_vn!("seed-read-date-vn", "Seed Read Date VN")

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => user.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    render_click(view, "open_review_dialog")
    render_submit(view, "save_review", %{"review" => blank_review_params()})

    assert %ReadingStatus{status: :read, date_finished: finished} =
             Repo.get_by!(ReadingStatus, user_id: user.id, visual_novel_id: vn.id)

    assert finished == Date.utc_today()
  end

  test "logging a read with a picked date keeps the picked date", %{conn: conn} do
    user = UserFixtures.insert_user!()
    vn = review_date_vn!("picked-read-date-vn", "Picked Read Date VN")

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => user.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    render_click(view, "open_review_dialog")
    render_click(view, "toggle_review_date_picker")
    shift_picker_to(view, ~D[2019-06-01])
    render_click(element(view, "#review-date-range-picker button[phx-value-date='2019-06-02']"))

    render_submit(view, "save_review", %{
      "review" => %{blank_review_params() | "date_finished" => "2019-06-02"}
    })

    assert %ReadingStatus{status: :read, date_finished: ~D[2019-06-02]} =
             Repo.get_by!(ReadingStatus, user_id: user.id, visual_novel_id: vn.id)
  end

  test "clearing the read date leaves it cleared instead of re-stamping today", %{conn: conn} do
    user = UserFixtures.insert_user!()
    vn = review_date_vn!("cleared-read-date-vn", "Cleared Read Date VN")

    {:ok, _} =
      Shelves.set_reading_status(user.id, vn.id, %{status: :read, date_finished: ~D[2019-06-02]})

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => user.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    render_click(view, "open_review_dialog")
    render_click(view, "toggle_review_date_picker")

    # The picker opens on the stored date's month, so no shifting is needed.
    # Clicking the selected day again clears it — a touched, deliberately blank
    # date must not be re-seeded on save.
    render_click(element(view, "#review-date-range-picker button[phx-value-date='2019-06-02']"))
    render_submit(view, "save_review", %{"review" => blank_review_params()})

    assert %ReadingStatus{date_finished: nil} =
             Repo.get_by!(ReadingStatus, user_id: user.id, visual_novel_id: vn.id)
  end

  defp blank_review_params do
    %{
      "status" => "READ",
      "rating" => "",
      "content" => "",
      "note" => "",
      "date_started" => "",
      "date_finished" => ""
    }
  end

  defp review_date_vn!(slug, title) do
    %VisualNovel{}
    |> VisualNovel.changeset(%{
      title: title,
      slug: slug,
      description: "A" <> String.duplicate(" read date visual novel description", 3)
    })
    |> Repo.insert!()
  end

  defp shift_picker_to(view, %Date{} = target) do
    today = Date.utc_today()
    delta = (target.year - today.year) * 12 + (target.month - today.month)
    btn = if delta < 0, do: "aria-label='Previous month'", else: "aria-label='Next month'"

    for _ <- 1..abs(delta) do
      render_click(element(view, "#review-date-range-picker button[#{btn}]"))
    end
  end

  test "remove VN asks for confirmation before clearing activity", %{conn: conn} do
    user = UserFixtures.insert_user!()

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Remove VN Confirm Test",
        slug: "remove-vn-confirm-test",
        description: "A" <> String.duplicate(" remove vn confirm visual novel description", 3)
      })
      |> Repo.insert!()

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => user.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    render_click(view, "set_status", %{"status" => "READ"})

    assert Repo.get_by(ReadingStatus, user_id: user.id, visual_novel_id: vn.id)

    html = render_click(view, "clear_status")

    assert html =~ "Delete all activity for this VN?"

    assert html =~
             "Your review, rating, reading status, and shelf entries will be permanently removed."

    assert Repo.get_by(ReadingStatus, user_id: user.id, visual_novel_id: vn.id)

    html = render_click(view, "close_clear_status_dialog")

    refute html =~ "Delete all activity for this VN?"
    assert Repo.get_by(ReadingStatus, user_id: user.id, visual_novel_id: vn.id)

    render_click(view, "clear_status")
    html = render_click(view, "confirm_clear_status")

    refute html =~ "Delete all activity for this VN?"
    refute Repo.get_by(ReadingStatus, user_id: user.id, visual_novel_id: vn.id)
  end

  test "signed-in users can vote and clear VN tag votes", %{conn: conn} do
    user = UserFixtures.insert_user!()

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Tag Vote Test",
        slug: "tag-vote-test",
        description: "A" <> String.duplicate(" tag vote visual novel description", 3)
      })
      |> Repo.insert!()

    tag =
      %Tag{}
      |> Tag.changeset(%{
        name: "Comedy",
        slug: "comedy",
        category: :content,
        kind: :genre
      })
      |> Repo.insert!()

    %VNTag{}
    |> VNTag.changeset(%{
      visual_novel_id: vn.id,
      tag_id: tag.id,
      vndb_vote_count: 10,
      vndb_avg_score: 2.0,
      relevance_score: 0.8,
      spoiler_level: :none
    })
    |> Repo.insert!()

    {:ok, view, html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => user.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    assert html =~ "Vote on Comedy"
    assert html =~ ~s(phx-value-vote="4")

    html = render_click(view, "vote_tag", %{"tag-id" => tag.id, "vote" => "4"})

    assert %VNTagVote{value: 4} =
             Repo.get_by(VNTagVote,
               user_id: user.id,
               visual_novel_id: vn.id,
               tag_id: tag.id
             )

    assert html =~ "Clear vote"
    assert html =~ ~s(aria-pressed="true")

    render_click(view, "clear_tag_vote", %{"tag-id" => tag.id})

    refute Repo.get_by(VNTagVote,
             user_id: user.id,
             visual_novel_id: vn.id,
             tag_id: tag.id
           )
  end

  test "signed-in users can search and add VN tags", %{conn: conn} do
    user = UserFixtures.insert_user!()
    suffix = System.unique_integer([:positive])

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Add Tag Test #{suffix}",
        slug: "add-tag-test-#{suffix}",
        description: "A" <> String.duplicate(" add tag visual novel description", 3)
      })
      |> Repo.insert!()

    source_vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Add Tag Source #{suffix}",
        slug: "add-tag-source-#{suffix}",
        description: "A" <> String.duplicate(" add tag source description", 3)
      })
      |> Repo.insert!()

    candidate_tag =
      %Tag{}
      |> Tag.changeset(%{
        name: "Romantic Comedy #{suffix}",
        slug: "romantic-comedy-#{suffix}",
        category: :content,
        kind: :genre
      })
      |> Repo.insert!()

    %VNTag{}
    |> VNTag.changeset(%{
      visual_novel_id: source_vn.id,
      tag_id: candidate_tag.id,
      vndb_vote_count: 20,
      vndb_avg_score: 2.2,
      relevance_score: 0.82,
      spoiler_level: :none
    })
    |> Repo.insert!()

    {:ok, view, html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => user.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    assert html =~ ~s(phx-click="open_tag_dialog")

    html = render_click(view, "open_tag_dialog")
    assert html =~ "Add tag"
    assert html =~ "Search tags..."

    html =
      render_change(view, "search_tags", %{
        "tag_search" => %{"query" => "romantic"}
      })

    assert html =~ "Romantic Comedy #{suffix}"
    assert html =~ "Content"

    html = render_click(view, "add_tag", %{"tag-id" => candidate_tag.id})

    assert %VNTagVote{value: 4} =
             Repo.get_by(VNTagVote,
               user_id: user.id,
               visual_novel_id: vn.id,
               tag_id: candidate_tag.id
             )

    refute html =~ "tag-dialog"
  end

  test "renders releases tab without requiring optional release flags", %{conn: conn} do
    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Release Test",
        slug: "release-test",
        description: "A" <> String.duplicate(" release visual novel description", 3)
      })
      |> Repo.insert!()

    %Release{}
    |> Release.changeset(%{
      visual_novel_id: vn.id,
      title: "Windows English Edition",
      release_date: ~D[2020-01-02],
      platforms: ["win"],
      languages: ["en"]
    })
    |> Repo.insert!()

    {:ok, view, html} = live_and_wait(conn, ~p"/vn/#{vn.slug}")

    refute html =~ "Windows English Edition"

    render_click(view, "switch_tab", %{"tab" => "releases"})
    assert render_async(view) =~ "Windows English Edition"
  end

  test "renders character cards without requiring image variants", %{conn: conn} do
    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Character Test",
        slug: "character-test",
        description: "A" <> String.duplicate(" character visual novel description", 3)
      })
      |> Repo.insert!()

    character =
      %Character{}
      |> Character.changeset(%{name: "Makise Kurisu"})
      |> Repo.insert!()

    %VNCharacter{}
    |> VNCharacter.changeset(%{
      visual_novel_id: vn.id,
      character_id: character.id,
      role: :main
    })
    |> Repo.insert!()

    {:ok, _view, html} = live_and_wait(conn, ~p"/vn/#{vn.slug}")

    assert html =~ "Makise Kurisu"
  end

  test "release filters narrow visible releases", %{conn: conn} do
    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Release Filter Test",
        slug: "release-filter-test",
        description: "A" <> String.duplicate(" release visual novel description", 3)
      })
      |> Repo.insert!()

    %Release{}
    |> Release.changeset(%{
      visual_novel_id: vn.id,
      title: "Windows English Edition",
      release_date: ~D[2020-01-02],
      platforms: ["win"],
      languages: ["en"]
    })
    |> Repo.insert!()

    %Release{}
    |> Release.changeset(%{
      visual_novel_id: vn.id,
      title: "Switch Japanese Edition",
      release_date: ~D[2021-01-02],
      platforms: ["swi"],
      languages: ["ja"]
    })
    |> Repo.insert!()

    {:ok, view, _html} = live_and_wait(conn, ~p"/vn/#{vn.slug}")

    render_click(view, "switch_tab", %{"tab" => "releases"})
    html = render_async(view)
    assert html =~ "Windows English Edition"
    refute html =~ "Switch Japanese Edition"

    render_change(view, "set_release_filters", %{
      "release_filters" => %{"language" => "ja", "platform" => "swi"}
    })

    html = render_async(view)

    assert html =~ "Switch Japanese Edition"
    refute html =~ "Windows English Edition"
  end

  # Guards the connect-param seeding path: the saved preference is honored on
  # mount, so the panel renders the right release without the client pushing a
  # correction event. If a future change re-adds a `release_filters` reset in
  # mount/handle_params, this fails — which is exactly the regression that
  # brought back the prod-only flicker.
  test "saved release filter preference seeds the panel on connect", %{conn: conn} do
    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Seeded Filter Test",
        slug: "seeded-filter-test",
        description: "A" <> String.duplicate(" release visual novel description", 3)
      })
      |> Repo.insert!()

    %Release{}
    |> Release.changeset(%{
      visual_novel_id: vn.id,
      title: "Windows English Edition",
      release_date: ~D[2020-01-02],
      platforms: ["win"],
      languages: ["en"]
    })
    |> Repo.insert!()

    %Release{}
    |> Release.changeset(%{
      visual_novel_id: vn.id,
      title: "Switch Japanese Edition",
      release_date: ~D[2021-01-02],
      platforms: ["swi"],
      languages: ["ja"]
    })
    |> Repo.insert!()

    conn =
      put_connect_params(conn, %{
        "release_filter_prefs" => Jason.encode!(%{language: "ja", platform: "swi"})
      })

    {:ok, view, _html} = live(conn, ~p"/vn/#{vn.slug}")
    render_async(view)

    render_click(view, "switch_tab", %{"tab" => "releases"})
    html = render_async(view)

    assert html =~ "Switch Japanese Edition"
    refute html =~ "Windows English Edition"
  end

  test "renders VN description as expanded markdown", %{conn: conn} do
    long_description =
      Enum.map_join(1..90, " ", fn _ -> "The quick brown fox jumps over the lazy dog." end)

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Description Toggle Test",
        slug: "description-toggle-test",
        description: long_description
      })
      |> Repo.insert!()

    {:ok, view, html} = live_and_wait(conn, ~p"/vn/#{vn.slug}")

    assert html =~ "The quick brown fox jumps over the lazy dog."
    refute html =~ ~s(phx-click="toggle_vn_description_desktop")
    refute html =~ ~s(phx-click="toggle_vn_description_mobile")

    assert render(view) =~ "The quick brown fox jumps over the lazy dog."
  end

  test "signed-in users can write and save a review", %{conn: conn} do
    user = UserFixtures.insert_user!()

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Write Review Test",
        slug: "write-review-test",
        description: "A" <> String.duplicate(" write review visual novel description", 3)
      })
      |> Repo.insert!()

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => user.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    html = render_click(view, "open_review_dialog")
    assert html =~ "Write a review..."

    content = "This review is comfortably longer than the forty character minimum."

    html =
      render_submit(view, "save_review", %{
        "review" => %{"content" => content, "status" => "READ"}
      })

    # Dialog closes on a successful save.
    refute html =~ "Write a review..."

    assert %Review{content: ^content} =
             Repo.get_by(Review, visual_novel_id: vn.id, user_id: user.id)
  end

  test "saving a too-short review shows an inline error and persists nothing", %{conn: conn} do
    user = UserFixtures.insert_user!()

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Short Review Test",
        slug: "short-review-test",
        description: "A" <> String.duplicate(" short review visual novel description", 3)
      })
      |> Repo.insert!()

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => user.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    render_click(view, "open_review_dialog")

    html =
      render_submit(view, "save_review", %{
        "review" => %{"content" => "too short", "status" => "READ"}
      })

    # Dialog stays open with the inline minimum-length error; nothing saved.
    assert html =~ "Review must be at least 40 characters"
    assert html =~ "Write a review..."
    refute Repo.get_by(Review, visual_novel_id: vn.id, user_id: user.id)
  end

  test "closing the review editor dismisses it without a discard confirmation", %{conn: conn} do
    user = UserFixtures.insert_user!()

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Close Review Test",
        slug: "close-review-test",
        description: "A" <> String.duplicate(" close review visual novel description", 3)
      })
      |> Repo.insert!()

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => user.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    render_click(view, "open_review_dialog")
    # Mirror an in-progress edit so a stale dirty-check would have triggered the
    # old confirmation. Closing must still dismiss silently.
    render_change(view, "update_review_form", %{"review" => %{"content" => "work in progress"}})

    html = render_click(view, "close_review_dialog")

    refute html =~ "Write a review..."
    refute html =~ "Discard changes?"
  end

  test "users can delete an existing review through the confirmation dialog", %{conn: conn} do
    user = UserFixtures.insert_user!()

    vn =
      %VisualNovel{}
      |> VisualNovel.changeset(%{
        title: "Delete Review Test",
        slug: "delete-review-test",
        description: "A" <> String.duplicate(" delete review visual novel description", 3)
      })
      |> Repo.insert!()

    assert {:ok, _review} =
             Reviews.create_review(user.id, vn.id, %{
               content: "This existing review is long enough to satisfy the validation rules."
             })

    {:ok, view, _html} =
      conn
      |> Plug.Test.init_test_session(%{"current_user_id" => user.id})
      |> live_and_wait(~p"/vn/#{vn.slug}")

    render_click(view, "open_review_dialog")

    html = render_click(view, "open_review_delete_dialog")
    assert html =~ "Delete review?"
    assert html =~ "This action cannot be undone."
    # Confirmation alone doesn't delete.
    assert Repo.get_by(Review, visual_novel_id: vn.id, user_id: user.id)

    html = render_click(view, "delete_review")

    refute html =~ "Delete review?"
    refute html =~ "Write a review..."
    refute Repo.get_by(Review, visual_novel_id: vn.id, user_id: user.id)
  end

  defp live_and_wait(conn, path) do
    {:ok, view, _html} = live(conn, path)
    {:ok, view, render_async(view)}
  end
end
