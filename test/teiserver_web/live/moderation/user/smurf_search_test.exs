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
  defp row_order(html) do
    [_, body] = Regex.run(~r{<tbody[^>]*>(.*?)</tbody>}s, html)

    Regex.scan(~r{<td>(sort_probe_[a-z]+)</td>}, body)
    |> Enum.map(fn [_, name] -> name end)
    |> Enum.reject(&(&1 == "sort_probe_target"))
  end

  defp click_sort(view, column) do
    view
    |> element(~s{th.sortable-header button[phx-value-column="#{column}"]})
    |> render_click()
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
  end

  defp auth(_state) do
    TeiserverTestLib.senior_moderator_permissions()
    |> GeneralTestLib.conn_setup()
    |> TeiserverTestLib.conn_setup()
  end
end
