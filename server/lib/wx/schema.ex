defmodule Wx.Schema do
  @moduledoc "Shared setup for synced entity schemas: client-generated UUIDv7 ids, revision, soft delete."

  defmacro __using__(_opts) do
    quote do
      use Ecto.Schema
      import Ecto.Changeset

      @primary_key {:id, :binary_id, autogenerate: false}
      @foreign_key_type :binary_id
      @timestamps_opts [type: :utc_datetime_usec, inserted_at: :created_at]
    end
  end

  @doc "Fields every synced schema has, for use inside `schema/2`."
  defmacro synced_fields do
    quote do
      field :revision, :integer, default: 1
      field :deleted_at, :utc_datetime_usec
      timestamps()
    end
  end
end

defmodule Wx.Root do
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  schema "roots" do
    synced_fields()
  end
end

defmodule Wx.User do
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  schema "users" do
    field :root_id, :binary_id
    field :name, :string
    field :email, :string
    field :avatar_key, :string
    field :kind, :string, default: "person"
    field :owner_id, :binary_id
    # Agents only, synced: the colour key of its hexagon (Wx.AgentColors).
    field :agent_color, :string
    # Agents only, seen by their owner (not synced): which assistant it is for
    # ("claude", "chatgpt"), and whose work it picks up ("owner" or "anyone").
    field :assistant, :string
    field :pickup_from, :string, default: "owner"
    field :apple_sub, :string
    # Signing in with a self-hosted server's own provider (Wx.OIDC): which one, and its id for them.
    field :oidc_issuer, :string
    field :oidc_sub, :string
    field :device_card_closed, :boolean, default: false
    # Apple's refresh token (encrypted) and the client it was given to: revoked with the account (Wx.AppleTokens).
    field :apple_refresh_token, :string, redact: true
    field :apple_client_id, :string
    # Manages people on a self-hosted server (Wx.People). Not synced.
    field :server_admin, :boolean, default: false
    synced_fields()
  end

  def changeset(user, attrs) do
    user
    |> cast(attrs, [:name, :email, :avatar_key])
    |> validate_required([:name, :email])
    |> Wx.Limits.validate_text(:name, :name_length)
    |> validate_change(:avatar_key, fn :avatar_key, key ->
      # Exactly as Wx.Accounts.avatar_upload/4 makes them.
      made? = is_binary(key) and String.starts_with?(key, "avatars/#{user.id}/") and String.replace_prefix(key, "avatars/#{user.id}/", "") =~ ~r/\A[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/
      if is_nil(key) or made?, do: [], else: [avatar_key: "must be one of your uploads"]
    end)
    |> validate_format(:email, ~r/^[^\s@]+@[^\s@]+$/)
    |> unique_constraint(:email, name: :users_email_index)
  end
end

defmodule Wx.ApiToken do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: false}
  @foreign_key_type :binary_id

  schema "api_tokens" do
    field :user_id, :binary_id
    field :token_hash, :binary
    field :name, :string
    field :device_id, :binary_id
    field :last_used_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec, inserted_at: :created_at, updated_at: false)
  end
end

defmodule Wx.List do
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  schema "lists" do
    field :title, :string
    field :position, :string
    field :is_inbox, :boolean, default: false
    field :mixed, :boolean, default: true
    field :shared_folder_id, :binary_id
    field :created_by_id, :binary_id
    field :deleted_by_id, :binary_id
    synced_fields()
  end

  def changeset(list, attrs) do
    list
    # Every list is mixed (notes, links and files beside to-dos). The column stays,
    # always true, for older apps that still read it; what they send for it is ignored.
    |> cast(attrs, [:title, :position])
    |> validate_required([:title, :position])
    |> Wx.Limits.validate_text(:title, :title_length)
    |> Wx.Schema.Validations.validate_position(:position)
  end
end

defmodule Wx.ListMembership do
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  @roles Wx.Permissions.roles()
  @statuses ~w(pending accepted)

  schema "list_memberships" do
    field :user_id, :binary_id
    field :list_id, :binary_id
    field :role, :string
    field :can_invite, :boolean, default: false
    field :status, :string
    field :invited_by_id, :binary_id
    # The address that was invited, until it's accepted: never sent as a membership's own (Wx.UserEmails).
    field :invited_email, :string
    field :sidebar_position, :string
    field :private_folder_id, :binary_id
    field :created_by_id, :binary_id
    synced_fields()
  end

  def roles, do: @roles
  def statuses, do: @statuses

  def changeset(membership, attrs) do
    membership
    |> cast(attrs, [:role, :can_invite, :status, :sidebar_position, :private_folder_id])
    |> validate_required([:role, :status, :sidebar_position])
    |> validate_inclusion(:role, @roles)
    |> validate_inclusion(:status, @statuses)
    |> Wx.Schema.Validations.validate_position(:sidebar_position)
    |> unique_constraint([:user_id, :list_id], name: :list_memberships_live_user_list_index)
  end
end

defmodule Wx.Task do
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  @recurrence_types ~w(day week month year)
  @kinds ~w(todo page link file)

  def kinds, do: @kinds

  schema "tasks" do
    field :list_id, :binary_id
    field :title, :string
    field :position, :string
    field :starred, :boolean, default: false
    field :due_date, :date
    field :recurrence_type, :string
    field :recurrence_interval, :integer
    # A weekly repeat's weekdays (ISO: Monday 1 … Sunday 7), sorted; nil: the due date's day.
    field :recurrence_days, {:array, :integer}
    # What it counts from: nil, the due date; "completed", the day it's completed.
    field :recurrence_from, :string
    field :completed, :boolean, default: false
    field :completed_at, :utc_datetime_usec
    field :completed_by_id, :binary_id
    field :created_via, :string
    field :completed_via, :string
    field :assigned_via, :string
    field :agent_claimed, :boolean, default: false
    field :next_occurrence_id, :binary_id
    field :assignee_id, :binary_id
    field :assigned_by_id, :binary_id
    field :assigned_at, :utc_datetime_usec
    field :created_by_id, :binary_id
    field :kind, :string, default: "todo"
    field :url, :string
    # Who put it in the Trash (Wx.Trash); `deleted_at` says when.
    field :deleted_by_id, :binary_id
    synced_fields()
  end

  @editable ~w(list_id title position starred due_date recurrence_type recurrence_interval recurrence_days recurrence_from completed assignee_id kind url)a
  @max_title 255

  def editable_fields, do: @editable

  @doc "The longest title a to-do takes (WxCore's `TaskRecord.maxTitle`)."
  def max_title, do: @max_title

  @doc "A title cut to fit, for imports and other places that make to-dos from outside text."
  def fit_title(title) when is_binary(title), do: title |> split_title() |> elem(0)
  def fit_title(title), do: title

  @doc """
  A title that's too long ends at the last word that fits, and `rest` is what's left, for the top
  of the to-do's page (`Wx.Pages.write_at_start/3`): nothing typed is lost. `{title, nil}` when it
  fits. WxCore's `TaskRecord.split` is the same (fixtures/long_titles.json).
  """
  def split_title(title, max \\ @max_title)
  def split_title(title, max) when is_binary(title) do
    if String.length(title) <= max do
      {title, nil}
    else
      chars = String.graphemes(title)
      cut =
        if Enum.at(chars, max) =~ ~r/^\s$/u do
          max
        else
          chars |> Enum.take(max) |> Enum.with_index() |> Enum.filter(fn {c, i} -> i > 0 and c =~ ~r/^\s$/u end) |> List.last() |> then(&if(&1, do: elem(&1, 1), else: max))
        end

      {head, tail} = Enum.split(chars, cut)
      rest = tail |> Enum.join() |> String.trim()
      {head |> Enum.join() |> String.trim_trailing(), if(rest == "", do: nil, else: rest)}
    end
  end

  def split_title(title, _), do: {title, nil}

  def changeset(task, attrs) do
    task
    # kind is never null: a client that sends null (an old row) means "unchanged".
    |> cast(attrs |> Wx.Schema.Validations.drop_nulls(["kind"]) |> page_not_note(), @editable)
    |> validate_required([:list_id, :title, :position])
    |> validate_inclusion(:recurrence_type, @recurrence_types)
    |> validate_number(:recurrence_interval, greater_than: 0)
    |> recurrence_days()
    |> recurrence_from()
    |> validate_inclusion(:kind, @kinds)
    # A title is one line in a row: 255 characters at most. Checked only when
    # the title changes, so an older, longer title can still be completed or moved.
    |> validate_length(:title, max: @max_title)
    |> validate_length(:url, max: 4000)
    |> Wx.Schema.Validations.validate_not_script(:url)
    |> only_todos_complete()
    |> Wx.Schema.Validations.validate_position(:position)
  end

  # Days only for weekly repeats: changed to another repeat (an older app's menu) or none, they go.
  # Kept sorted, each once; an empty list is none.
  defp recurrence_days(changeset) do
    days = get_field(changeset, :recurrence_days)

    cond do
      is_nil(days) -> changeset
      get_field(changeset, :recurrence_type) != "week" or days == [] -> put_change(changeset, :recurrence_days, nil)
      Enum.all?(days, &(&1 in 1..7)) -> put_change(changeset, :recurrence_days, days |> Enum.uniq() |> Enum.sort())
      true -> add_error(changeset, :recurrence_days, "must be weekdays, 1 (Monday) to 7 (Sunday)")
    end
  end

  # Only a repeat counts from anything; "due" is the usual, kept as nil.
  defp recurrence_from(changeset) do
    from = get_field(changeset, :recurrence_from)

    cond do
      is_nil(from) -> changeset
      is_nil(get_field(changeset, :recurrence_type)) or from == "due" -> put_change(changeset, :recurrence_from, nil)
      from == "completed" -> changeset
      true -> add_error(changeset, :recurrence_from, "must be due or completed")
    end
  end

  # A page item was called a note: older apps still send "note", stored as "page".
  defp page_not_note(%{"kind" => "note"} = attrs), do: %{attrs | "kind" => "page"}
  defp page_not_note(%{kind: "note"} = attrs), do: %{attrs | kind: "page"}
  defp page_not_note(attrs), do: attrs

  # Only to-dos complete: a page, link or file can't be ticked.
  defp only_todos_complete(changeset) do
    if get_field(changeset, :kind) != "todo" and get_field(changeset, :completed) == true,
      do: add_error(changeset, :completed, "only to-dos can be completed"),
      else: changeset
  end
end

defmodule Wx.Schema.Validations do
  @moduledoc false
  import Ecto.Changeset

  @doc "Leaves out these keys when they're null (columns that are never null, where null means unchanged)."
  def drop_nulls(attrs, keys) when is_map(attrs) do
    Map.reject(attrs, fn {k, v} -> is_nil(v) and to_string(k) in keys end)
  end

  def drop_nulls(attrs, _keys), do: attrs

  @doc "An address can't be a script, or a file on one computer. Browsers skip spaces and control characters in a scheme, so they don't count."
  def validate_not_script(changeset, field) do
    validate_change(changeset, field, fn ^field, value ->
      if String.replace(value, ~r/[\x00-\x20]/, "") =~ ~r/\A(javascript|data|vbscript|file):/i, do: [{field, "can't be a script or a file on one computer"}], else: []
    end)
  end

  def validate_position(changeset, field) do
    validate_change(changeset, field, fn ^field, value ->
      if Wx.FractionalIndex.valid?(value), do: [], else: [{field, "is not a valid position key"}]
    end)
  end
end

defmodule Wx.PrivateFolder do
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  schema "private_folders" do
    field :user_id, :binary_id
    field :title, :string
    field :sidebar_position, :string
    synced_fields()
  end

  def changeset(folder, attrs) do
    folder
    |> cast(attrs, [:title, :sidebar_position])
    |> validate_required([:title, :sidebar_position])
    |> Wx.Limits.validate_text(:title, :title_length)
    |> Wx.Schema.Validations.validate_position(:sidebar_position)
  end
end

defmodule Wx.SharedFolder do
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  schema "shared_folders" do
    field :title, :string
    field :created_by_id, :binary_id
    field :deleted_by_id, :binary_id
    synced_fields()
  end

  def changeset(folder, attrs) do
    folder
    |> cast(attrs, [:title])
    |> validate_required([:title])
    |> Wx.Limits.validate_text(:title, :title_length)
  end
end

defmodule Wx.FolderMembership do
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  schema "folder_memberships" do
    field :user_id, :binary_id
    field :shared_folder_id, :binary_id
    field :role, :string
    field :can_invite, :boolean, default: false
    field :status, :string
    field :invited_by_id, :binary_id
    # The address that was invited, until it's accepted: never sent as a membership's own (Wx.UserEmails).
    field :invited_email, :string
    field :sidebar_position, :string
    field :created_by_id, :binary_id
    synced_fields()
  end

  def changeset(membership, attrs) do
    membership
    |> cast(attrs, [:role, :can_invite, :status, :sidebar_position])
    |> validate_required([:role, :status, :sidebar_position])
    |> validate_inclusion(:role, Wx.ListMembership.roles())
    |> validate_inclusion(:status, Wx.ListMembership.statuses())
    |> Wx.Schema.Validations.validate_position(:sidebar_position)
    |> unique_constraint([:user_id, :shared_folder_id], name: :folder_memberships_live_user_folder_index)
  end
end
