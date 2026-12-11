defmodule TeiserverWeb.Live.ModerationLive.User.SmurfSearchTest do
  alias Teiserver.Account
  alias Teiserver.Helpers.GeneralTestLib
  alias Teiserver.Repo

  use TeiserverWeb.ConnCase

  import Phoenix.LiveViewTest

  defp set_last_login(user, naive) do
    {:ok, _} =
      user
      |> Ecto.Changeset.change(last_login: DateTime.from_naive!(naive, "Etc/UTC"))
      |> Repo.update()
  end

  # Names of the probe users, in the order they appear in the results table.
  # The pinned selected-user row (the target) is excluded - it never sorts.
  defp row_order(html, prefix \\ "sort_probe") do
    [_, body] = Regex.run(~r{<tbody[^>]*>(.*?)</tbody>}s, html)

    Regex.scan(~r{<td>(#{prefix}_[a-z]+)</td>}, body)
    |> Enum.map(fn [_, name] -> name end)
    |> Enum.reject(&(&1 == "#{prefix}_target"))
  end

  defp click_sort(view, column) do
    view
    |> element(~s{th.sortable-header button[phx-value-column="#{column}"]})
    |> render_click()
  end

  defp insert_key_at(user, type, value, %DateTime{} = at) do
    {:ok, key} = Account.create_smurf_key(user.id, type, value)
    key |> Ecto.Changeset.change(last_updated: at) |> Repo.update!()
  end

  # Values in the Key list table (the tbody holding the toggle checkboxes),
  # top to bottom.
  defp key_list_order(html) do
    html
    |> String.split("<tbody")
    |> Enum.find(fn part -> part =~ "toggle_key" end)
    |> then(fn body ->
      Regex.scan(~r{<td>\s*(order_probe_[a-z]+)\s*</td>}, body || "")
      |> Enum.map(fn [_, value] -> value end)
    end)
  end

  # Smurf key type ids are cached in Teiserver's app cache (outside test
  # transactions). If a sandboxed test transaction creates a type, the
  # rollback leaves a stale id in the cache and later tests hit FK
  # violations on create_smurf_key. Seed the types in a non-sandboxed
  # checkout (like test_helper.exs does) after clearing the cache, so the
  # cached ids point at persistent rows.
  setup_all do
    Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)
    Teiserver.cache_delete(:teiserver_account_smurf_key_types, ~w(ip wb1 client_app_hash))

    for name <- ~w(ip wb1 client_app_hash) do
      Account.get_or_add_smurf_key_type(name)
    end

    Ecto.Adapters.SQL.Sandbox.checkin(Repo)
    :ok
  end

  describe "column sorting" do
    setup [:auth]

    test "defaults to most recent login, then sorts by name, key match and play time", %{
      conn: conn
    } do
      target = GeneralTestLib.make_user(%{"name" => "sort_probe_target"})

      alpha = GeneralTestLib.make_user(%{"name" => "sort_probe_aaa"})
      zulu = GeneralTestLib.make_user(%{"name" => "sort_probe_zzz"})
      matched = GeneralTestLib.make_user(%{"name" => "sort_probe_mmm"})

      # Each probe shares exactly one distinct key with the target so all
      # three show up in the results; the "wb1" column is the key-column test
      Account.create_smurf_key(target.id, "ip", "203.0.113.61")
      Account.create_smurf_key(zulu.id, "ip", "203.0.113.61")

      Account.create_smurf_key(target.id, "wb1", "sort_probe_wb1_value")
      Account.create_smurf_key(matched.id, "wb1", "sort_probe_wb1_value")

      Account.create_smurf_key(target.id, "client_app_hash", "sort_probe_cah_value")
      Account.create_smurf_key(alpha.id, "client_app_hash", "sort_probe_cah_value")

      # Deliberately conflicting orders across columns:
      #   login:     zulu > matched > alpha
      #   name:      alpha < matched < zulu
      #   playtime:  matched > zulu > alpha
      set_last_login(zulu, ~N[2026-06-01 00:00:00])
      set_last_login(matched, ~N[2026-03-01 00:00:00])
      set_last_login(alpha, ~N[2026-01-01 00:00:00])

      Account.update_user_stat(alpha.id, %{"player_minutes" => 10})
      Account.update_user_stat(zulu.id, %{"player_minutes" => 100})
      Account.update_user_stat(matched.id, %{"player_minutes" => 900})

      {:ok, view, html} = live(conn, ~p"/moderation/users/#{target.id}/smurf_search")

      assert row_order(html) == ["sort_probe_zzz", "sort_probe_mmm", "sort_probe_aaa"]

      # Alphabetical: asc then desc
      assert click_sort(view, "name") |> row_order() == [
               "sort_probe_aaa",
               "sort_probe_mmm",
               "sort_probe_zzz"
             ]

      assert click_sort(view, "name") |> row_order() == [
               "sort_probe_zzz",
               "sort_probe_mmm",
               "sort_probe_aaa"
             ]

      # Numerical: play time desc then asc
      assert click_sort(view, "playtime") |> row_order() == [
               "sort_probe_mmm",
               "sort_probe_zzz",
               "sort_probe_aaa"
             ]

      assert click_sort(view, "playtime") |> row_order() == [
               "sort_probe_aaa",
               "sort_probe_zzz",
               "sort_probe_mmm"
             ]

      # Key column: presence of a match (desc by default puts the match first)
      assert click_sort(view, "wb1") |> row_order() |> hd() == "sort_probe_mmm"

      # Clicking again flips: no-match users first, the matched one last
      final_html = click_sort(view, "wb1")
      assert row_order(final_html) |> List.last() == "sort_probe_mmm"

      # And a sort direction indicator renders on the active column
      assert final_html =~ "fa-arrow-up" or final_html =~ "fa-arrow-down"
    end

    test "checkboxes enable and disable individual keys and all keys", %{conn: conn} do
      target = GeneralTestLib.make_user(%{"name" => "toggle_probe_target"})
      alpha = GeneralTestLib.make_user(%{"name" => "toggle_probe_aaa"})
      matched = GeneralTestLib.make_user(%{"name" => "toggle_probe_mmm"})

      Account.create_smurf_key(target.id, "ip", "203.0.113.77")
      Account.create_smurf_key(alpha.id, "ip", "203.0.113.77")
      Account.create_smurf_key(target.id, "wb1", "toggle_probe_wb1_value")
      Account.create_smurf_key(matched.id, "wb1", "toggle_probe_wb1_value")

      {:ok, view, html} = live(conn, ~p"/moderation/users/#{target.id}/smurf_search")

      assert row_order(html, "toggle_probe") |> Enum.sort() == [
               "toggle_probe_aaa",
               "toggle_probe_mmm"
             ]

      # Everything defaults to enabled
      assert has_element?(view, ~s{input[data-key-type="wb1"][checked]})
      assert has_element?(view, ~s{input[data-key-master][checked]})

      # Disabling the wb1 key drops only the match it drove
      html = view |> element(~s{input[data-key-type="wb1"]}) |> render_click()
      assert row_order(html, "toggle_probe") == ["toggle_probe_aaa"]
      refute has_element?(view, ~s{input[data-key-type="wb1"][checked]})
      refute has_element?(view, ~s{input[data-key-master][checked]})

      # Re-enabling brings the match back
      html = view |> element(~s{input[data-key-type="wb1"]}) |> render_click()

      assert row_order(html, "toggle_probe") |> Enum.sort() == [
               "toggle_probe_aaa",
               "toggle_probe_mmm"
             ]

      # Master checkbox disables everything
      html = view |> element(~s{input[data-key-master]}) |> render_click()
      assert row_order(html, "toggle_probe") == []

      # ... and enables it all again
      html = view |> element(~s{input[data-key-master]}) |> render_click()

      assert row_order(html, "toggle_probe") |> Enum.sort() == [
               "toggle_probe_aaa",
               "toggle_probe_mmm"
             ]
    end

    test "key list stays newest-first and in stable order across toggles", %{conn: conn} do
      target = GeneralTestLib.make_user(%{"name" => "order_probe_target"})

      # aaa newest; mmm and zzz share a timestamp (key sets do this in fakedata)
      insert_key_at(target, "ip", "order_probe_aaa", ~U[2026-06-01 00:00:00Z])
      insert_key_at(target, "wb1", "order_probe_mmm", ~U[2026-03-01 00:00:00Z])
      insert_key_at(target, "client_app_hash", "order_probe_zzz", ~U[2026-03-01 00:00:00Z])

      {:ok, view, html} = live(conn, ~p"/moderation/users/#{target.id}/smurf_search")

      # Ties on last_updated fall back to newest id first (deterministic)
      expected = ["order_probe_aaa", "order_probe_zzz", "order_probe_mmm"]
      assert key_list_order(html) == expected

      # Toggling rows must not shuffle the list (updates move the row
      # physically in postgres; order has to come from the sort, not the heap)
      html = view |> element(~s{input[data-key-type="wb1"]}) |> render_click()
      assert key_list_order(html) == expected

      html = view |> element(~s{input[data-key-type="client_app_hash"]}) |> render_click()
      assert key_list_order(html) == expected

      html = view |> element(~s{input[data-key-master]}) |> render_click()
      assert key_list_order(html) == expected
    end
  end

  defp auth(_state) do
    TeiserverTestLib.senior_moderator_permissions()
    |> GeneralTestLib.conn_setup()
    |> TeiserverTestLib.conn_setup()
  end
end
