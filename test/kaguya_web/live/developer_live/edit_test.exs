defmodule KaguyaWeb.DeveloperLive.EditTest do
  use KaguyaWeb.ConnCase, async: false

  import Ecto.Query

  alias Kaguya.Producers.{Producer, ProducerExternalLink}
  alias Kaguya.Repo
  alias Kaguya.Revisions.Change
  alias Kaguya.Users.User
  alias KaguyaWeb.UserAuth

  test "renders auth prompt for anonymous viewers", %{conn: conn} do
    producer = insert_producer!("Anon Dev")

    {:ok, _view, html} = live(conn, ~p"/developer/#{producer.slug}/edit")

    assert html =~ "Sign in to edit this developer."
  end

  test "submits producer edits and normalizes full social URLs", %{conn: conn} do
    producer = insert_producer!("Patchouli Works")
    user = insert_user!()

    {:ok, view, _html} =
      conn
      |> log_in(user)
      |> live(~p"/developer/#{producer.slug}/edit")

    expected_path = "/developer/#{producer.slug}"

    assert {:error, {:live_redirect, %{to: ^expected_path}}} =
             view
             |> element("form#developer-edit-form")
             |> render_submit(%{
               "developer" => %{
                 "name" => "Patchouli Works Studio",
                 "description" => "Updated profile",
                 "producer_type" => "developer",
                 "language" => "ja",
                 "summary" => "Updated core fields",
                 "external_links" => %{
                   "0" => %{"site" => "twitter", "value" => "https://x.com/patchouliworks"}
                 }
               }
             })

    updated = Repo.get!(Producer, producer.id)
    assert updated.name == "Patchouli Works Studio"
    assert updated.description == "Updated profile"
    assert updated.producer_type == "developer"
    assert updated.language == "ja"

    links =
      Repo.all(
        from l in ProducerExternalLink,
          where: l.producer_id == ^producer.id,
          select: {l.site, l.value}
      )

    assert links == [{"twitter", "patchouliworks"}]
  end

  test "moderator hide via Edit form sets hidden_at and records :hide action", %{conn: conn} do
    producer = insert_producer!("Foggy Studio")
    mod = insert_mod!()

    {:ok, view, _html} =
      conn
      |> log_in(mod)
      |> live(~p"/developer/#{producer.slug}/edit")

    expected_path = "/developer/#{producer.slug}"

    assert {:error, {:live_redirect, %{to: ^expected_path}}} =
             view
             |> element("form#developer-edit-form")
             |> render_submit(%{
               "developer" => %{
                 "name" => producer.name,
                 "description" => "",
                 "producer_type" => "",
                 "language" => "",
                 "summary" => "Spam entry",
                 "is_hidden" => "true"
               }
             })

    updated = Repo.get!(Producer, producer.id)
    refute is_nil(updated.hidden_at)
    refute updated.is_locked

    change = latest_change!(producer.id)
    assert change.action == :hide
    assert change.summary == "Spam entry"
  end

  test "non-mod cannot escalate via forged is_locked param", %{conn: conn} do
    producer = insert_producer!("Locked-target Studio")
    user = insert_user!()

    {:ok, view, _html} =
      conn
      |> log_in(user)
      |> live(~p"/developer/#{producer.slug}/edit")

    expected_path = "/developer/#{producer.slug}"

    # User has no `mod_db` and no admin/moderator role. They submit a normal
    # edit + a forged is_locked=true. The mod-only fieldset isn't rendered for
    # them, but a crafted POST is the actual attack we defend against.
    assert {:error, {:live_redirect, %{to: ^expected_path}}} =
             view
             |> element("form#developer-edit-form")
             |> render_submit(%{
               "developer" => %{
                 "name" => "Renamed",
                 "description" => "",
                 "producer_type" => "",
                 "language" => "",
                 "summary" => "Just a rename",
                 "is_locked" => "true",
                 "is_hidden" => "true"
               }
             })

    updated = Repo.get!(Producer, producer.id)
    refute updated.is_locked
    assert is_nil(updated.hidden_at)
    assert updated.name == "Renamed"

    change = latest_change!(producer.id)
    assert change.action == :edit
  end

  test "moderator can reach the Edit form on a locked entry", %{conn: conn} do
    producer = insert_locked_producer!("Vault Studio")
    mod = insert_mod!()

    {:ok, _view, html} =
      conn
      |> log_in(mod)
      |> live(~p"/developer/#{producer.slug}/edit")

    # If the lock-gate still applied to mods we'd see the "is locked" message;
    # instead the editing form (and the Moderation fieldset) renders.
    refute html =~ "is locked and cannot be edited"
    assert html =~ "developer-edit-form"
    assert html =~ "Moderation"
  end

  test "non-mod still gets the locked redirect on a locked entry", %{conn: conn} do
    producer = insert_locked_producer!("Sealed Studio")
    user = insert_user!()

    {:ok, _view, html} =
      conn
      |> log_in(user)
      |> live(~p"/developer/#{producer.slug}/edit")

    assert html =~ "is locked and cannot be edited"
    refute html =~ "developer-edit-form"
  end

  test "renders auth prompt for anonymous viewers on the create page", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/contribute/developer")

    assert html =~ "Sign in to add a developer."
  end

  test "blocks creating for users without editing permission", %{conn: conn} do
    user = insert_restricted_user!()

    {:ok, _view, html} =
      conn
      |> log_in(user)
      |> live(~p"/contribute/developer")

    assert html =~ "You do not have permission to add a developer."
  end

  test "creates a developer from the create form", %{conn: conn} do
    user = insert_user!()

    {:ok, view, _html} =
      conn
      |> log_in(user)
      |> live(~p"/contribute/developer")

    assert {:error, {:live_redirect, %{to: "/developer/created-test-studio"}}} =
             view
             |> element("form#developer-edit-form")
             |> render_submit(%{
               "developer" => %{
                 "name" => "Created Test Studio",
                 "description" => "A brand new studio",
                 "producer_type" => "developer",
                 "language" => "ja",
                 "summary" => "",
                 "external_links" => %{
                   "0" => %{"site" => "twitter", "value" => "https://x.com/createdstudio"}
                 }
               }
             })

    created = Repo.get_by!(Producer, slug: "created-test-studio")
    assert created.name == "Created Test Studio"
    assert created.description == "A brand new studio"
    assert created.producer_type == "developer"
    assert created.language == "ja"

    links =
      Repo.all(
        from l in ProducerExternalLink,
          where: l.producer_id == ^created.id,
          select: {l.site, l.value}
      )

    assert links == [{"twitter", "createdstudio"}]
  end

  test "navigation guard tracks link buttons and resets when edits are undone", %{conn: conn} do
    {:ok, view, _} = conn |> log_in(insert_user!()) |> live(~p"/contribute/developer")
    assert has_element?(view, "#developer-edit-form[phx-hook=UnsavedChanges][data-dirty=false]")
    render_click(element(view, "#producer-add-link"))
    assert has_element?(view, "#developer-edit-form[data-dirty=true]")
    render_click(element(view, "#producer-remove-link-0"))
    assert has_element?(view, "#developer-edit-form[data-dirty=false]")

    render_change(element(view, "#developer-edit-form"), %{"developer" => %{"name" => "Draft"}})
    assert has_element?(view, "#developer-edit-form[data-dirty=true]")
    render_change(element(view, "#developer-edit-form"), %{"developer" => %{"name" => ""}})
    assert has_element?(view, "#developer-edit-form[data-dirty=false]")
  end

  test "rejected save preserves the form and navigation protection", %{conn: conn} do
    {:ok, view, _} = conn |> log_in(insert_user!()) |> live(~p"/contribute/developer")

    render_submit(element(view, "#developer-edit-form"), %{
      "developer" => %{"name" => "", "description" => "Keep this draft"}
    })

    assert has_element?(view, "#developer-edit-form[data-dirty=true]")
    assert has_element?(view, "#developer-edit-form textarea", "Keep this draft")
  end

  test "saving a synced producer keeps type, language and link sites the editor doesn't list",
       %{conn: conn} do
    producer =
      insert_producer!("Synced Studio")
      |> Ecto.Changeset.change(%{producer_type: "company", language: "it"})
      |> Repo.update!()

    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.insert_all(ProducerExternalLink, [
      %{
        producer_id: producer.id,
        site: "website",
        value: "https://synced.example",
        inserted_at: now,
        updated_at: now
      },
      %{
        producer_id: producer.id,
        site: "enwiki",
        value: "Synced_Studio",
        inserted_at: now,
        updated_at: now
      },
      %{
        producer_id: producer.id,
        site: "jawiki",
        value: "シンクド",
        inserted_at: now,
        updated_at: now
      }
    ])

    {:ok, view, _html} =
      conn
      |> log_in(insert_user!())
      |> live(~p"/developer/#{producer.slug}/edit")

    # form/3 submits the values the rendered selects actually hold, as a browser would.
    assert {:error, {:live_redirect, _}} =
             view
             |> form("#developer-edit-form", %{
               "developer" => %{"description" => "Fixed a typo", "summary" => "Typo fix"}
             })
             |> render_submit()

    updated = Repo.get!(Producer, producer.id)
    assert updated.description == "Fixed a typo"
    assert updated.producer_type == "company"
    assert updated.language == "it"

    links =
      Repo.all(
        from l in ProducerExternalLink,
          where: l.producer_id == ^producer.id,
          order_by: l.site,
          select: {l.site, l.value}
      )

    assert links == [
             {"enwiki", "Synced_Studio"},
             {"jawiki", "シンクド"},
             {"website", "https://synced.example"}
           ]
  end

  test "a new link row survives picking its site first and typing a URL", %{conn: conn} do
    producer = insert_producer!("Row Studio")

    {:ok, view, _html} =
      conn
      |> log_in(insert_user!())
      |> live(~p"/developer/#{producer.slug}/edit")

    view |> element("#producer-add-link") |> render_click()

    view
    |> form("#developer-edit-form", %{
      "developer" => %{"external_links" => %{"0" => %{"site" => "twitter"}}}
    })
    |> render_change()

    assert has_element?(
             view,
             ~s(select[name="developer[external_links][0][site]"] option[value="twitter"][selected])
           )

    view
    |> form("#developer-edit-form", %{
      "developer" => %{"external_links" => %{"0" => %{"value" => "https:"}}}
    })
    |> render_change()

    assert has_element?(
             view,
             ~s(select[name="developer[external_links][0][site]"] option[value="twitter"][selected])
           )

    assert {:error, {:live_redirect, _}} =
             view
             |> form("#developer-edit-form", %{
               "developer" => %{
                 "summary" => "Add twitter",
                 "external_links" => %{"0" => %{"value" => "https://x.com/rowstudio"}}
               }
             })
             |> render_submit()

    assert Repo.all(
             from l in ProducerExternalLink,
               where: l.producer_id == ^producer.id,
               select: {l.site, l.value}
           ) == [{"twitter", "rowstudio"}]
  end

  test "a blank link row is dropped on save", %{conn: conn} do
    producer = insert_producer!("Blank Row")

    {:ok, view, _html} =
      conn
      |> log_in(insert_user!())
      |> live(~p"/developer/#{producer.slug}/edit")

    view |> element("#producer-add-link") |> render_click()

    assert {:error, {:live_redirect, _}} =
             view
             |> form("#developer-edit-form", %{
               "developer" => %{"description" => "New", "summary" => "Describe"}
             })
             |> render_submit()

    assert Repo.aggregate(
             from(l in ProducerExternalLink, where: l.producer_id == ^producer.id),
             :count
           ) == 0
  end

  test "two links for the same site show an error instead of crashing", %{conn: conn} do
    producer = insert_producer!("Two Sites")

    {:ok, view, _html} =
      conn
      |> log_in(insert_user!())
      |> live(~p"/developer/#{producer.slug}/edit")

    html =
      view
      |> element("form#developer-edit-form")
      |> render_submit(%{
        "developer" => %{
          "name" => "Two Sites",
          "summary" => "Add homepages",
          "external_links" => %{
            "0" => %{"site" => "website", "value" => "https://jp.example"},
            "1" => %{"site" => "website", "value" => "https://en.example"}
          }
        }
      })

    assert html =~ "Each site can have only one link"

    assert Repo.aggregate(
             from(l in ProducerExternalLink, where: l.producer_id == ^producer.id),
             :count
           ) == 0
  end

  test "the context rejects duplicate link sites without raising" do
    assert {:error, {:duplicate_link_site, "website"}} =
             Kaguya.Producers.create_from_edit(%{
               name: "Dup Context",
               external_links: [
                 %{site: "website", value: "https://a.example"},
                 %{site: "website", value: "https://b.example"}
               ]
             })
  end

  defp insert_producer!(name) do
    %Producer{}
    |> Producer.changeset(%{name: name})
    |> Repo.insert!()
  end

  defp insert_locked_producer!(name) do
    insert_producer!(name)
    |> Ecto.Changeset.change(%{is_locked: true})
    |> Repo.update!()
  end

  defp insert_user! do
    suffix = System.unique_integer([:positive])

    %User{}
    |> User.create_changeset(%{
      id: Ecto.UUID.generate(),
      username: "developer_edit_user_#{suffix}",
      display_name: "Developer Editor #{suffix}",
      email: "developer-edit-#{suffix}@example.com"
    })
    |> Repo.insert!()
  end

  defp insert_mod! do
    insert_user!()
    |> Ecto.Changeset.change(%{mod_db: true, role: :moderator})
    |> Repo.update!()
  end

  defp insert_restricted_user! do
    insert_user!()
    |> Ecto.Changeset.change(%{can_edit: false})
    |> Repo.update!()
  end

  # ensure_initial_revision/3 synthesizes a r1 `:create` row before the user's
  # edit lands when none exists, so a freshly-inserted producer accumulates
  # two `changes` rows after one user save. Look at the highest revision.
  defp latest_change!(entity_id) do
    Repo.one!(
      from c in Change,
        where: c.entity_id == ^entity_id,
        order_by: [desc: c.revision_number],
        limit: 1
    )
  end

  defp log_in(conn, %User{} = user) do
    conn
    |> Plug.Test.init_test_session(%{})
    |> UserAuth.log_in_user(user)
  end
end
