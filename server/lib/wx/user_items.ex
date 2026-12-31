defmodule Wx.Setting do
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  # Keys and allowed values come from the shared fixtures/settings.json (read at compile time).
  @spec_path Path.expand("../../../fixtures/settings.json", __DIR__)
  @external_resource @spec_path
  @spec_json @spec_path |> File.read!() |> Jason.decode!()
  @allowed Map.fetch!(@spec_json, "settings")
  @labels Map.new(Map.fetch!(@spec_json, "labels"), fn {key, options} -> {key, Enum.map(options, &List.to_tuple/1)} end)

  def allowed, do: @allowed

  @doc "What Settings calls a setting's values: `{label, value}`, in order (WxCore's `SettingOptions`)."
  def options("smart_list." <> _), do: Map.fetch!(@labels, "smart_list")
  def options(key), do: Map.fetch!(@labels, key)

  @doc "What a setting is when it was never written (WxCore's `settingDefaults`)."
  def default("smart_list.today"), do: "show"
  def default("smart_list." <> kind) when kind in ~w(all completed), do: "hide"
  def default("smart_list." <> _), do: "auto"
  def default("new_todo_position"), do: "top"
  def default("background"), do: "default"
  def default("theme"), do: Wx.Theme.default_name()
  def default("appearance"), do: "system"
  def default("font"), do: "theme"
  def default("badge"), do: "off"
  def default("activity_read_at"), do: ""
  def default("start_week"), do: "monday"
  def default("time_zone"), do: ""
  def default("languages"), do: ""
  def default("group_by." <> _), do: "auto"
  def default("smart_query." <> _), do: "auto"
  def default(_), do: "true"

  # A saved search: one row each, `saved_search.` and its id. The value is the JSON of its title,
  # query and position (WxCore's `SavedSearch`).
  @saved_search ~r/\Asaved_search\.[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/

  @doc "How many searches a person can keep."
  def saved_searches, do: 50

  def saved_search?(key), do: is_binary(key) and Regex.match?(@saved_search, key)

  schema "settings" do
    field :user_id, :binary_id
    field :key, :string
    field :value, :string
    synced_fields()
  end

  def create_changeset(setting, attrs) do
    setting
    |> cast(attrs, [:key, :value])
    |> validate_required([:key, :value])
    |> validate_change(:key, fn :key, key -> if Map.has_key?(@allowed, key) or saved_search?(key), do: [], else: [key: "is not a known setting"] end)
    |> validate_value()
    |> unique_constraint([:user_id, :key], name: :settings_live_user_key_index)
  end

  def changeset(setting, attrs) do
    setting |> cast(attrs, [:value]) |> validate_required([:value]) |> validate_value()
  end

  defp validate_value(changeset) do
    key = get_field(changeset, :key)
    value = get_field(changeset, :value)

    ok =
      case @allowed[key] do
        values when is_list(values) -> value in values
        %{"pattern" => pattern} -> is_binary(value) and Regex.match?(Regex.compile!(pattern), value)
        nil -> not saved_search?(key) or saved_search_value?(value)
      end

    if ok, do: changeset, else: add_error(changeset, :value, "is not allowed for #{key}")
  end

  defp saved_search_value?(value) do
    with true <- is_binary(value) and byte_size(value) <= 8_000,
         {:ok, %{"title" => title, "query" => query, "position" => position} = kept} when map_size(kept) == 3 <- Jason.decode(value) do
      Enum.all?([{title, 255}, {query, 500}, {position, 2_000}], fn {text, most} ->
        is_binary(text) and text != "" and String.length(text) <= most
      end)
    else
      _ -> false
    end
  end
end

defmodule Wx.Reminder do
  @moduledoc """
  One person's reminder for a to-do (private to them). `remind_at` is when it
  fires. `mode` says what it means: "relative" is `day_offset` days from the
  to-do's due date (0 the due day, -1 the day before) at `local_time` in
  `time_zone`, so it follows the due date when anyone moves it and is carried
  to a repeat's next to-do; "fixed" is the instant itself. `Wx.ReminderRule`
  does the arithmetic; `Wx.UserItems` resolves a relative one against its
  to-do's due date on every write.

  Older clients write `remind_at` alone: that's an instant they chose, so it
  makes the reminder fixed. A write that names neither leaves the rule alone.

  `snoozed_until` is when one put off from its notification rings again: its own
  time stays, and the later of the two counts (`Wx.ReminderRule.rings_at/1`).
  A write of its own time that doesn't name it ends the snooze.
  """
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  @modes ~w(fixed relative)

  schema "reminders" do
    field :user_id, :binary_id
    field :task_id, :binary_id
    field :remind_at, :utc_datetime_usec
    field :mode, :string, default: "fixed"
    field :day_offset, :integer
    field :local_time, :time
    field :time_zone, :string
    field :snoozed_until, :utc_datetime_usec
    synced_fields()
  end

  @rule ~w(remind_at mode day_offset local_time time_zone)a

  def create_changeset(reminder, attrs) do
    reminder
    |> cast(attrs, [:task_id, :snoozed_until | @rule])
    |> validate_required([:task_id])
    |> validate_rule(attrs)
    |> unique_constraint([:user_id, :task_id], name: :reminders_live_user_task_index)
  end

  def changeset(reminder, attrs) do
    attrs = attrs |> legacy() |> awake()
    reminder |> cast(attrs, [:snoozed_until | @rule]) |> validate_rule(attrs)
  end

  # `remind_at` without `mode`: an older client's chosen instant.
  defp legacy(%{"remind_at" => _} = attrs) when not is_map_key(attrs, "mode"),
    do: Map.merge(attrs, %{"mode" => "fixed", "day_offset" => nil, "local_time" => nil})

  defp legacy(attrs), do: attrs

  # A new time from a client that doesn't know about snoozing.
  defp awake(%{"snoozed_until" => _} = attrs), do: attrs
  defp awake(attrs), do: if(Enum.any?(@rule, &is_map_key(attrs, Atom.to_string(&1))), do: Map.put(attrs, "snoozed_until", nil), else: attrs)

  defp validate_rule(changeset, _attrs) do
    changeset = validate_inclusion(changeset, :mode, @modes)

    case get_field(changeset, :mode) do
      "relative" ->
        changeset
        |> validate_required([:day_offset, :local_time, :time_zone])
        |> validate_number(:day_offset, greater_than_or_equal_to: -365, less_than_or_equal_to: 365)
        |> validate_change(:time_zone, fn :time_zone, zone ->
          if Wx.ReminderRule.known_zone?(zone), do: [], else: [time_zone: "is not a time zone this server knows"]
        end)

      _ ->
        changeset
        |> put_change(:day_offset, nil)
        |> put_change(:local_time, nil)
        |> validate_required([:remind_at])
        |> validate_change(:time_zone, fn :time_zone, zone ->
          if is_nil(zone) or Wx.ReminderRule.known_zone?(zone), do: [], else: [time_zone: "is not a time zone this server knows"]
        end)
    end
  end
end

defmodule Wx.ReadMarker do
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  schema "read_markers" do
    field :user_id, :binary_id
    field :task_id, :binary_id
    field :read_through_id, :binary_id
    synced_fields()
  end

  def create_changeset(marker, attrs) do
    marker
    |> cast(attrs, [:task_id, :read_through_id])
    |> validate_required([:task_id, :read_through_id])
    |> unique_constraint([:user_id, :task_id], name: :read_markers_live_user_task_index)
  end

  def changeset(marker, attrs), do: marker |> cast(attrs, [:read_through_id]) |> validate_required([:read_through_id])
end

defmodule Wx.UserItems do
  @moduledoc """
  Writes for entities that belong to one user alone and live under their
  root: settings, read markers and reminders. Changing one bumps only
  the owner's user and root.

  Each type is described by a spec: the schema, how to validate a create, and
  (optionally) which list or task it refers to, which must be readable.
  """

  import Ecto.Query
  alias Wx.{Repo, User}
  alias Wx.Sync.{Params, Reads, Result, Tree}

  defmodule Spec do
    @moduledoc false
    defstruct [:schema, :create_changeset, :changeset, refers_to: nil, unique_by: nil]
  end

  def spec(:setting) do
    %Spec{schema: Wx.Setting, create_changeset: &Wx.Setting.create_changeset/2, changeset: &Wx.Setting.changeset/2, unique_by: :key}
  end

  def spec(:reminder) do
    %Spec{schema: Wx.Reminder, create_changeset: &Wx.Reminder.create_changeset/2, changeset: &Wx.Reminder.changeset/2, refers_to: :task}
  end

  def spec(:read_marker) do
    %Spec{schema: Wx.ReadMarker, create_changeset: &Wx.ReadMarker.create_changeset/2, changeset: &Wx.ReadMarker.changeset/2, refers_to: :task}
  end

  def list(%User{id: id}, type) do
    %Spec{schema: schema} = spec(type)
    schema |> where([r], r.user_id == ^id and is_nil(r.deleted_at)) |> order_by(:id) |> Repo.all()
  end

  def create(%User{} = user, type, params) do
    %Spec{} = spec = spec(type)

    with {:ok, id} <- Params.id(params) do
      Result.transact(fn ->
        case Repo.get(spec.schema, id) do
          %{user_id: owner} = row when owner == user.id ->
            %Result{value: row, changes: [row]}

          %{} ->
            {:error, :id_taken}

          nil ->
            with :ok <- check_reference(user, spec, params),
                 :ok <- check_room(user, type, params),
                 {:ok, row} <- struct(spec.schema, id: id, user_id: user.id) |> spec.create_changeset.(params) |> resolve(params["task_id"]) |> insert_row(),
                 :ok <- after_write(row, row.revision) do
              %Result{value: row, changes: [row], users: Tree.bump(%{users: [user.id]})}
            end
        end
      end)
    end
  end

  def update(%User{} = user, type, id, params) do
    %Spec{} = spec = spec(type)

    with {:ok, base} <- Params.revision(params) do
      Result.transact(fn ->
        with {:ok, row} <- locked_own(user, spec.schema, id),
             :ok <- Params.check_revision(row, base),
             {:ok, updated} <- row |> spec.changeset.(params) |> resolve_again(user) |> update_row(),
             # The bump below moves the revision once: delivery is for that one.
             :ok <- after_write(updated, row.revision + 1) do
          users = Tree.bump(%{rows: [{spec.schema, id}], users: [user.id]})
          row = Repo.get!(spec.schema, id)
          %Result{value: row, changes: [row], users: users}
        end
      end)
    end
  end

  @doc """
  Several settings in one write: every change is saved, or none is. Each item is a setting's
  `id`, `key` and `value`; with a `revision` it changes that row (from that revision), without
  one it's a new row. Choosing a theme writes the theme and the font kept on screen this way, so
  a refused theme can't leave the font changed. Rows are locked in id order, then written, then
  each changed row and the user are bumped once.
  """
  def write_settings(%User{} = user, items) when is_list(items) and items != [] do
    most = map_size(Wx.Setting.allowed()) + Wx.Setting.saved_searches()

    cond do
      length(items) > most -> {:error, {:invalid, "at most #{most} settings in one write (one for each setting there is)"}}
      not Enum.all?(items, &is_map/1) -> {:error, {:invalid, "each setting is an object with an id, a key and a value"}}
      true -> write_settings_checked(user, items)
    end
  end

  def write_settings(_user, _items), do: {:error, {:invalid, "no settings"}}

  defp write_settings_checked(user, items) do
    spec = spec(:setting)
    ids = Enum.map(items, &Params.id/1)
    keys = items |> Enum.map(& &1["key"]) |> Enum.reject(&is_nil/1)

    cond do
      Enum.any?(ids, &match?({:error, _}, &1)) -> {:error, {:invalid, "a setting's id is malformed"}}
      length(Enum.uniq(ids)) != length(ids) -> {:error, {:invalid, "a setting appears twice"}}
      length(Enum.uniq(keys)) != length(keys) -> {:error, {:invalid, "a setting's key appears twice"}}
      true ->
        Result.transact(fn ->
          existing =
            Wx.Setting
            |> where([s], s.id in ^Enum.map(ids, fn {:ok, id} -> id end))
            |> order_by(:id)
            |> lock("FOR NO KEY UPDATE")
            |> Repo.all()
            |> Map.new(&{&1.id, &1})

          items
          |> Enum.sort_by(& &1["id"])
          |> Enum.reduce_while({[], []}, fn item, {rows, bumped} ->
            case write_setting(user, spec, Map.get(existing, item["id"]), item) do
              {:ok, row, :updated} -> {:cont, {[row | rows], [{Wx.Setting, row.id} | bumped]}}
              {:ok, row, :created} -> {:cont, {[row | rows], bumped}}
              {:error, _} = error -> {:halt, error}
            end
          end)
          |> case do
            {:error, _} = error ->
              error

            {rows, bumped} ->
              users = Tree.bump(%{rows: bumped, users: [user.id]})
              rows = Enum.map(rows, &Repo.get!(Wx.Setting, &1.id)) |> Enum.sort_by(& &1.id)
              %Result{value: hd(rows), changes: rows, users: users}
          end
        end)
    end
  end

  defp write_setting(user, spec, row, %{"revision" => _} = item) do
    with {:ok, base} <- Params.revision(item),
         %{user_id: owner, deleted_at: nil} = row when owner == user.id <- row || {:error, :not_found},
         :ok <- Params.check_revision(row, base),
         {:ok, updated} <- row |> spec.changeset.(item) |> update_row(),
         :ok <- after_write(updated, row.revision + 1) do
      {:ok, updated, :updated}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp write_setting(user, spec, row, item) do
    case row do
      %{user_id: owner} = row when owner == user.id ->
        {:ok, row, :created}

      %{} ->
        {:error, :id_taken}

      nil ->
        with :ok <- check_room(user, :setting, item),
             {:ok, row} <- struct(spec.schema, id: item["id"], user_id: user.id) |> spec.create_changeset.(item) |> insert_row(),
             :ok <- after_write(row, row.revision) do
          {:ok, row, :created}
        end
    end
  end

  def delete(%User{} = user, type, id, params) do
    %Spec{} = spec = spec(type)

    with {:ok, base} <- Params.revision(params) do
      Result.transact(fn ->
        with {:ok, row} <- locked_own(user, spec.schema, id),
             :ok <- Params.check_revision(row, base) do
          Repo.update_all(where(spec.schema, id: ^id), set: [deleted_at: DateTime.utc_now()])
          users = Tree.bump(%{rows: [{spec.schema, id}], users: [user.id]})
          row = Repo.get!(spec.schema, id)
          %Result{value: row, changes: [row], users: users}
        end
      end)
    end
  end

  # Saved searches are the settings there can be any number of.
  defp check_room(user, :setting, %{"key" => "saved_search." <> _}) do
    kept = from(s in Wx.Setting, where: s.user_id == ^user.id and is_nil(s.deleted_at) and like(s.key, "saved\\_search.%"))
    most = Wx.Setting.saved_searches()
    if Repo.aggregate(kept, :count) < most, do: :ok, else: {:error, {:invalid, "at most #{most} saved searches"}}
  end

  defp check_room(_user, _type, _params), do: :ok

  # A reference to a task must point at one the user can read. Lock the to-do
  # (FOR SHARE) first, so the insert's foreign-key share lock on it follows
  # the global order (tasks come first), and a due date being changed at the
  # same time is either committed before a relative reminder reads it or sees
  # the new reminder when it moves the to-do's reminders (`Wx.Tasks.update/3`).
  defp check_reference(_user, %Spec{refers_to: nil}, _params), do: :ok

  defp check_reference(user, %Spec{refers_to: :task}, params) do
    task_id = Map.get(params, "task_id")

    with true <- Wx.UUIDv7.valid?(task_id) || {:error, :not_found},
         %Wx.Task{list_id: list_id, deleted_at: nil} <- Repo.get(Wx.Task, task_id) || {:error, :not_found},
         true <- Reads.readable_list?(user, list_id) || {:error, :not_found} do
      Repo.one(from(t in Wx.Task, where: t.id == ^task_id, lock: "FOR SHARE", select: t.id))
      :ok
    else
      %Wx.Task{} -> {:error, :not_found}
      other -> other
    end
  end

  # A relative reminder fires from its to-do's due date: resolve it now. An
  # update reads the to-do without locking it (the reminder is locked, and a
  # due-date change locks the to-do's reminders after it, so it recomputes
  # from whatever this write commits).
  defp resolve(%Ecto.Changeset{data: %Wx.Reminder{}, valid?: true} = cs, task_id) do
    if Ecto.Changeset.get_field(cs, :mode) == "relative" do
      case Repo.get(Wx.Task, task_id) do
        %Wx.Task{due_date: %Date{} = due} ->
          at = Wx.ReminderRule.resolve(due, Ecto.Changeset.get_field(cs, :day_offset), Ecto.Changeset.get_field(cs, :local_time), Ecto.Changeset.get_field(cs, :time_zone))
          Ecto.Changeset.put_change(cs, :remind_at, at)

        _ ->
          Ecto.Changeset.add_error(cs, :mode, "a reminder relative to the due date needs a due date")
      end
    else
      cs
    end
  end

  defp resolve(cs, _task_id), do: cs

  # Someone who can't see the to-do any more isn't told its due date: their reminder keeps the
  # time it had (and isn't delivered, `Wx.Reminders.deliver/3`).
  defp resolve_again(%Ecto.Changeset{data: %Wx.Reminder{task_id: task_id}} = cs, user) do
    list_id = Repo.one(from t in Wx.Task, where: t.id == ^task_id, select: t.list_id)
    if list_id && Reads.readable_list?(user, list_id), do: resolve(cs, task_id), else: cs
  end

  defp resolve_again(cs, _user), do: cs

  # Reminders get a delivery job, in the same transaction as the write, for
  # the revision the write leaves (`Wx.Reminders.deliver/3`).
  defp after_write(%Wx.Reminder{} = reminder, revision) do
    Wx.Reminders.schedule(reminder, revision)
    :ok
  end

  defp after_write(_row, _revision), do: :ok

  defp locked_own(user, schema, id) do
    case Wx.UUIDv7.valid?(id) && schema |> where(id: ^id) |> lock("FOR NO KEY UPDATE") |> Repo.one() do
      %{user_id: owner, deleted_at: nil} = row when owner == user.id -> {:ok, row}
      _ -> {:error, :not_found}
    end
  end

  defp insert_row(changeset) do
    case Repo.insert(changeset) do
      {:ok, row} -> {:ok, row}
      {:error, cs} -> {:error, {:invalid, cs}}
    end
  end

  defp update_row(changeset) do
    case Repo.update(changeset) do
      {:ok, row} -> {:ok, row}
      {:error, cs} -> {:error, {:invalid, cs}}
    end
  end
end
