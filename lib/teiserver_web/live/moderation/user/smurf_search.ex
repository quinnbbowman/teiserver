defmodule TeiserverWeb.ModerationLive.User.SmurfSearch do
  @moduledoc false
  alias Teiserver.Account
  alias Teiserver.Account.SmurfKey
  alias Teiserver.Account.UserLib
  alias Teiserver.Account.UserQueries
  alias Teiserver.Battle
  alias TeiserverWeb.ModerationLive.UserComponents

  use TeiserverWeb, :live_view

  import Teiserver.Logging.Helpers, only: [add_audit_log: 3]

  @default_sort_column "last_login"
  @sort_dir_asc_by_default ~w(name email client)
  @epoch ~N[1970-01-01 00:00:00]

  @impl LiveView
  def mount(_params, _session, socket) do
    {:ok, socket}
  end

  @impl LiveView
  def handle_params(%{"id" => id}, _url, socket) when is_connected?(socket) do
    %{scope: scope} = socket.assigns

    user =
      UserQueries.users()
      |> UserQueries.where_id(id)
      |> UserQueries.load_user_stat()
      |> Repo.one()

    if UserLib.can_access_user?(user, scope) do
      user_stats = Account.get_user_stat_data(user.id)

      socket
      |> assign(
        user: user,
        user_stats: user_stats,
        moderator?: allow?(scope, "Moderator")
      )
      |> get_smurf_data()
      |> noreply()
    else
      if user do
        add_audit_log(scope, "User access attempt", %{
          user_id: user && user.id,
          page: "moderation/users/#{user.id}/smurf_search"
        })
      end

      socket
      |> put_flash(:error, "Unable to access this user")
      |> redirect(to: ~p"/moderation/users/#{user.id}/smurf_search")
      |> noreply()
    end
  end

  def handle_params(%{"id" => id}, _url, socket) do
    socket
    |> assign(
      user: nil,
      user_id: id
    )
    |> noreply()
  end

  @impl LiveView
  def handle_event("sort", %{"column" => column}, socket) do
    {new_column, new_dir} =
      case {socket.assigns[:sort_column], socket.assigns[:sort_dir]} do
        {^column, :asc} -> {column, :desc}
        {^column, :desc} -> {column, :asc}
        _ -> {column, default_sort_dir(column)}
      end

    {:noreply,
     socket
     |> assign(sort_column: new_column, sort_dir: new_dir)
     |> reapply_sort()}
  end

  @impl LiveView
  def handle_event("toggle_key", %{"id" => id, "enabled" => enabled}, socket) do
    key = Repo.get(SmurfKey, id)

    if key && key.user_id == socket.assigns.user.id do
      {:ok, _} = key |> Ecto.Changeset.change(active: enabled == "true") |> Repo.update()
      {:noreply, get_smurf_data(socket)}
    else
      {:noreply, put_flash(socket, :error, "Unable to find that key")}
    end
  end

  @impl LiveView
  def handle_event("toggle_all_keys", %{"enabled" => enabled}, socket) do
    enabled? = enabled == "true"

    Enum.each(socket.assigns.all_user_keys, fn key ->
      {:ok, _} = key |> Ecto.Changeset.change(active: enabled?) |> Repo.update()
    end)

    {:noreply, get_smurf_data(socket)}
  end

  defp get_smurf_data(%Socket{assigns: assigns} = socket) do
    %{user: user} = assigns

    all_user_keys =
      Account.list_smurf_keys(
        search: [
          user_id: user.id
        ],
        limit: :infinity,
        preload: [:type],
        order_by: "Newest first"
      )
      # SQL ORDER BY last_updated alone leaves ties unordered (key sets share
      # a timestamp), and toggling a key moves its row physically, shuffling
      # tied rows between queries. Sort with id as tiebreaker so the visible
      # order is newest-first and stable across toggles.
      |> Enum.sort_by(&{&1.last_updated, &1.id}, &>=/2)

    key_count_by_type_name =
      all_user_keys
      |> Enum.group_by(fn k -> k.type.name end, fn _key -> 1 end)
      |> Enum.map(fn {k, vs} -> {k, Enum.count(vs)} end)
      |> Enum.sort(&<=/2)

    user_key_lookup =
      all_user_keys
      |> Map.new(fn k -> {k.value, k} end)

    # Page-level filter only: Account.smurf_search/1 is shared with the ban
    # flow, admin pages and coordinator commands, so the enable/disable
    # toggle must not change what it returns - we just drop the match groups
    # whose driving key (on this user) has been disabled here.
    active_key_pairs =
      all_user_keys
      |> Enum.filter(& &1.active)
      |> MapSet.new(fn k -> {k.type.name, k.value} end)

    matching_keys =
      user
      |> Account.smurf_search()
      |> Enum.filter(fn {{type, value}, _matches} ->
        MapSet.member?(active_key_pairs, {type, value})
      end)

    key_types =
      matching_keys
      |> Enum.map(fn {{type, _value}, _matches} -> type end)
      |> Enum.uniq()
      |> Enum.sort()

    users =
      matching_keys
      |> Enum.map(fn {{_type, _value}, matches} ->
        matches
        |> Enum.map(fn m -> m.user end)
      end)
      |> List.flatten()
      |> Map.new(fn user -> {user.id, user} end)
      |> Enum.map(fn {_id, user} -> user end)
      |> Enum.sort_by(
        fn user ->
          user.last_login
        end,
        &>=/2
      )

    # Next we want to know the date of the key we matched against for that user
    key_lookup =
      matching_keys
      |> Enum.map(fn {{matched_type, _matched_value}, matches} ->
        matches
        |> Enum.map(fn match ->
          {{matched_type, match.user_id}, match}
        end)
      end)
      |> List.flatten()
      |> Enum.sort_by(fn {_k, v} -> v.last_updated end, &<=/2)
      |> Map.new()

    stats_map =
      users
      |> Map.new(fn %{id: id} ->
        {id, Account.get_user_stat_data(id)}
      end)

    games_allied =
      users
      |> Map.new(fn %{id: id} ->
        {id,
         Battle.list_matches(
           search: [ally_opponent: {user.id, id, nil}],
           limit: :infinity
         )
         |> length()}
      end)

    games_vs =
      users
      |> Map.new(fn %{id: id} ->
        {id,
         Battle.list_matches(
           search: [ally_opponent: {user.id, nil, id}],
           limit: :infinity
         )
         |> length()}
      end)

    socket
    |> assign(
      key_types: key_types,
      key_count_by_type_name: key_count_by_type_name,
      key_lookup: key_lookup,
      user_key_lookup: user_key_lookup,
      users: users,
      all_user_keys: all_user_keys,
      stats_map: stats_map,
      games_allied: games_allied,
      games_vs: games_vs,
      all_keys_active: all_user_keys != [] && Enum.all?(all_user_keys, & &1.active),
      sort_column: socket.assigns[:sort_column] || @default_sort_column,
      sort_dir: socket.assigns[:sort_dir] || :desc
    )
    |> reapply_sort()
  end

  # Sorting is done here, on the already assembled rows, rather than in the
  # queries - the result set is materialised in full anyway (limit: :infinity)
  # and combines data from several sources (stats, games, key matches).
  defp reapply_sort(%{assigns: assigns} = socket) do
    sorter =
      case assigns.sort_dir do
        :asc -> &<=/2
        _ -> &>=/2
      end

    sorted_users =
      Enum.sort_by(
        assigns.users,
        fn user -> sort_key(user, assigns.sort_column, assigns) end,
        sorter
      )

    assign(socket, sorted_users: sorted_users)
  end

  defp sort_key(user, column, assigns) do
    stats = Map.get(assigns.stats_map, user.id, %{})

    case column do
      "name" -> user.name || ""
      "email" -> user.email || ""
      "client" -> user.data["lobby_client"] || ""
      "winrate" -> numeric_stat(stats["win_rate.team"])
      "recents" -> numeric_stat(stats["recent_count.team"])
      "playtime" -> numeric_stat(stats["player_minutes"])
      "allied" -> Map.get(assigns.games_allied, user.id, 0)
      "vs" -> Map.get(assigns.games_vs, user.id, 0)
      "last_login" -> to_naive(user.last_login)
      "registered" -> to_naive(user.inserted_at)
      key_type -> if Map.has_key?(assigns.key_lookup, {key_type, user.id}), do: 1, else: 0
    end
  end

  defp numeric_stat(value) when is_number(value), do: value
  defp numeric_stat(_), do: -1

  defp to_naive(%DateTime{} = dt), do: DateTime.to_naive(dt)
  defp to_naive(%NaiveDateTime{} = dt), do: dt
  defp to_naive(_), do: @epoch

  defp default_sort_dir(column) do
    if column in @sort_dir_asc_by_default, do: :asc, else: :desc
  end

  attr :label, :string, required: true
  attr :column, :string, required: true
  attr :current, :string, default: nil
  attr :dir, :atom, default: :desc

  def sortable_th(assigns) do
    ~H"""
    <th class="py-0 sortable-header">
      <button
        type="button"
        class="btn btn-sm btn-link p-0 text-uppercase"
        style="font-size: 0.8rem;"
        phx-click="sort"
        phx-value-column={@column}
      >
        {@label}
        <i
          :if={@current == @column}
          class={"fa-solid #{if @dir == :asc, do: ~s|fa-arrow-up|, else: ~s|fa-arrow-down|}"}
        >
        </i>
      </button>
    </th>
    """
  end
end
