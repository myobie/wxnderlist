defmodule Wx.Note do
  @moduledoc """
  Legacy: a note row. Nothing makes them any more and no client draws them
  (the page holds an item's writing); they still sync, so older apps keep
  working. See docs/architecture.md, ### note.
  """
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  @fields [:body, :plain_text, :checklist, :checklist_total, :checklist_done]

  schema "notes" do
    field :task_id, :binary_id
    field :list_id, :binary_id
    field :body, :binary
    field :plain_text, :string, default: ""
    field :checklist, {:array, :map}, default: []
    field :checklist_total, :integer, default: 0
    field :checklist_done, :integer, default: 0
    field :created_by_id, :binary_id
    synced_fields()
  end

  def create_changeset(note, attrs), do: changeset(note, attrs)

  def changeset(note, attrs) do
    note |> cast(attrs, @fields) |> validate_required([:body]) |> Wx.Limits.validate_bytes(:body, :document_bytes) |> Wx.Limits.validate_bytes(:plain_text, :document_bytes)
  end
end

defmodule Wx.Page do
  @moduledoc """
  A to-do's page: one Automerge document whose root key `block_map` holds its
  writing (text blocks) and where its subtasks, files and links go
  (blocks pointing at them). At most one live page per to-do. `plain_text` is
  a projection the saving client sends (see `Wx.PageBlocks`).
  """
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  @fields [:body, :plain_text]

  schema "pages" do
    field :task_id, :binary_id
    field :list_id, :binary_id
    field :body, :binary
    field :plain_text, :string, default: ""
    field :created_by_id, :binary_id
    synced_fields()
  end

  def create_changeset(page, attrs), do: page |> cast(attrs, @fields, empty_values: []) |> validate()
  def changeset(page, attrs), do: page |> cast(attrs, @fields, empty_values: []) |> validate()

  defp validate(changeset) do
    changeset
    |> validate_required([:body])
    |> Wx.Limits.validate_bytes(:body, :document_bytes)
    |> Wx.Limits.validate_bytes(:plain_text, :document_bytes)
    |> then(&if get_field(&1, :plain_text) == nil, do: put_change(&1, :plain_text, ""), else: &1)
  end
end

defmodule Wx.Comment do
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  schema "comments" do
    field :task_id, :binary_id
    field :list_id, :binary_id
    field :author_id, :binary_id
    field :created_via, :string
    field :text, :string
    field :edited_at, :utc_datetime_usec
    synced_fields()
  end

  def create_changeset(comment, attrs), do: comment |> change(created_via: Wx.History.client_name()) |> cast(attrs, [:text]) |> validate_required([:text]) |> Wx.Limits.validate_text(:text, :comment_length)

  def changeset(comment, attrs) do
    comment
    |> cast(attrs, [:text])
    |> validate_required([:text])
    |> Wx.Limits.validate_text(:text, :comment_length)
    |> then(&if changed?(&1, :text), do: put_change(&1, :edited_at, DateTime.utc_now()), else: &1)
  end
end

defmodule Wx.Subtask do
  @moduledoc "A subtask: a title and a checkbox under a to-do (one level deep), ordered by position."
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  @fields [:title, :completed, :position]

  schema "subtasks" do
    field :task_id, :binary_id
    field :list_id, :binary_id
    field :title, :string
    field :completed, :boolean, default: false
    field :position, :string
    field :created_by_id, :binary_id
    synced_fields()
  end

  def create_changeset(subtask, attrs), do: subtask |> cast(attrs, @fields) |> validate()
  def changeset(subtask, attrs), do: subtask |> cast(attrs, @fields) |> validate()

  defp validate(changeset) do
    changeset
    |> update_change(:title, &(&1 && String.trim(&1)))
    |> validate_required([:title, :position])
    |> validate_length(:title, max: 1000)
    |> Wx.Schema.Validations.validate_position(:position)
  end
end

defmodule Wx.Link do
  @moduledoc """
  A link on a to-do: a web page, an email (`message://<Message-ID>`, which
  opens it in Mail wherever it's filed) or any address, with what the page
  said about itself when it was added (title, description, image, site) and
  optionally a snapshot (a file on the same to-do). Ordered by position.
  Not to be confused with `Wx.ItemLink` (two items linked to each other).
  """
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  @fields [:url, :title, :description, :image_url, :site_name, :snapshot_file_id, :position]
  # Addresses people keep: the web, email messages and addresses, phone numbers, apps' own links.
  @scheme ~r/^[a-z][a-z0-9+.-]{1,31}:/i

  schema "links" do
    field :task_id, :binary_id
    field :list_id, :binary_id
    field :url, :string
    field :title, :string
    field :description, :string
    field :image_url, :string
    field :site_name, :string
    field :snapshot_file_id, :binary_id
    field :position, :string
    field :created_by_id, :binary_id
    synced_fields()
  end

  def create_changeset(link, attrs), do: link |> cast(attrs, @fields) |> validate()
  def changeset(link, attrs), do: link |> cast(attrs, @fields) |> validate()

  defp validate(changeset) do
    changeset
    |> update_change(:url, &(&1 && String.trim(&1)))
    |> validate_required([:url, :position])
    |> validate_format(:url, @scheme, message: "must be an address with a scheme (https:, message:, mailto:…)")
    |> Wx.Schema.Validations.validate_not_script(:url)
    |> validate_length(:url, max: 4000)
    |> validate_length(:title, max: 1000)
    |> validate_length(:description, max: 4000)
    |> validate_length(:image_url, max: 4000)
    |> validate_length(:site_name, max: 200)
    |> Wx.Schema.Validations.validate_position(:position)
  end
end

defmodule Wx.ItemLink do
  @moduledoc """
  Two items linked ("related"). The link belongs to the list of the item it
  was made on (`task_id`, `list_id`) and syncs with that list. The other item
  may be in another list (`other_list_id`: where it was when linked), one the
  person making the link could see then. Only ids are kept, never a title.
  """
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  schema "item_links" do
    field :task_id, :binary_id
    field :other_task_id, :binary_id
    field :list_id, :binary_id
    field :other_list_id, :binary_id
    field :created_by_id, :binary_id
    synced_fields()
  end

  def create_changeset(link, attrs) do
    link
    |> cast(attrs, [:other_task_id])
    |> validate_required([:other_task_id])
    |> then(&if get_field(&1, :other_task_id) == get_field(&1, :task_id), do: add_error(&1, :other_task_id, "can't link an item to itself"), else: &1)
  end

  # A link has nothing to edit: unlink by deleting it.
  def changeset(link, _attrs), do: change(link)
end

defmodule Wx.Attachment do
  @moduledoc "A file attached to a to-do (table `files`; `File` is taken in Elixir)."
  use Wx.Schema
  import Wx.Schema, only: [synced_fields: 0]

  schema "files" do
    field :task_id, :binary_id
    field :list_id, :binary_id
    field :uploader_id, :binary_id
    field :name, :string
    field :content_type, :string
    field :byte_size, :integer
    field :storage_key, :string
    field :state, :string, default: "pending"
    synced_fields()
  end

  def create_changeset(file, attrs) do
    file
    |> cast(attrs, [:name, :content_type, :byte_size])
    |> validate_required([:name, :content_type, :byte_size])
    |> validate_length(:name, max: 1000)
    |> validate_length(:content_type, max: 255)
    |> validate_number(:byte_size, greater_than_or_equal_to: 0, less_than_or_equal_to: Wx.Limits.get(:file_bytes))
  end

  # A file's state only goes forward: pending, then ready once its bytes are there. Never back
  # to pending (that would let its upload start again, past the checks made at ready).
  def changeset(file, attrs) do
    file
    |> cast(attrs, [:name, :state])
    |> validate_required([:name])
    |> validate_length(:name, max: 1000)
    |> validate_inclusion(:state, ["pending", "ready"])
    |> validate_change(:state, fn :state, state -> if file.state == "ready" and state != "ready", do: [state: "can't go back to pending"], else: [] end)
  end
end

defmodule Wx.ListItems do
  @moduledoc """
  Notes, comments, files, subtasks, item links, links and pages: children of a to-do that sync per list.

  They carry `task_id` for meaning and `list_id` for sync. Creating one locks
  the to-do (FOR SHARE), then the list and its access rows; changing or
  deleting one locks the child row, then the list and its access rows (not the
  to-do). Either way it bumps the list chain, not the to-do. When a to-do moves, its children move
  with it (`move_children/3`, called from `Wx.Tasks`).
  """

  import Ecto.Query
  alias Wx.{Lists, Permissions, Repo, Task, User}
  alias Wx.Sync.{Params, Reads, Result, Tree}
  alias Wx.Sync.Tree.Access

  @types [:note, :comment, :file, :subtask, :item_link, :link, :page]

  def types, do: @types
  def schema(:note), do: Wx.Note
  def schema(:comment), do: Wx.Comment
  def schema(:file), do: Wx.Attachment
  def schema(:subtask), do: Wx.Subtask
  def schema(:item_link), do: Wx.ItemLink
  def schema(:link), do: Wx.Link
  def schema(:page), do: Wx.Page

  defp owner_field(:note), do: :created_by_id
  defp owner_field(:comment), do: :author_id
  defp owner_field(:file), do: :uploader_id
  defp owner_field(:subtask), do: :created_by_id
  defp owner_field(:item_link), do: :created_by_id
  defp owner_field(:link), do: :created_by_id
  defp owner_field(:page), do: :created_by_id

  defp create_capability(:comment), do: :comment
  defp create_capability(_), do: :write_tasks

  @doc "Creates a child of a to-do. `extra` sets server-side fields (a file's storage key, say)."
  def create(%User{} = user, type, params, extra \\ %{}) do
    schema = schema(type)

    with {:ok, id} <- Params.id(params),
         {:ok, params} <- decode_body(type, params) do
      Result.transact(fn ->
        case Repo.get(schema, id) do
          nil -> if Wx.DeletedAtSweeper.swept?(id), do: {:error, :not_found}, else: insert(user, type, id, params, extra)
          # A retry of your own create gets the row back, but only while you can still read it.
          row ->
            cond do
              Map.get(row, owner_field(type)) != user.id -> {:error, :id_taken}
              by_ids(user, type, [id]) == [] -> {:error, :not_found}
              not Permissions.can?(Reads.membership_in_list(user, row.list_id), create_capability(type)) -> {:error, :forbidden}
              true -> %Result{value: row, changes: [row]}
            end
        end
      end)
    end
  end

  defp insert(user, type, id, params, extra) do
    task_id = Map.get(params, "task_id")

    with true <- Wx.UUIDv7.valid?(task_id) || {:error, {:invalid, "task_id is required"}},
         %Task{deleted_at: nil, list_id: list_id} <- lock_task(type, task_id) || {:error, :not_found},
         {:ok, list} <- Lists.locked_live_list(list_id),
         access = Tree.lock_access([list]),
         :ok <- Lists.authorize(Access.member(access, list_id, user.id), create_capability(type)),
         base = struct(schema(type), Map.merge(%{id: id, task_id: task_id, list_id: list_id}, extra)),
         base = Map.put(base, owner_field(type), user.id),
         {:ok, base} <- other_item_visible(type, base, params, list_id, user),
         :ok <- no_other_page(type, task_id),
         :ok <- Wx.Limits.child(type, schema(type), task_id),
         {:ok, changeset} <- write_changeset(type, list, base, params, :create),
         {:ok, row} <- insert_row(changeset) do
      users = Tree.bump_lists([list_id], access)
      %Result{value: row, changes: [row], users: users}
    else
      %Task{} -> {:error, :not_found}
      other -> other
    end
  end

  def update(%User{} = user, type, id, params, extra \\ %{}) do
    schema = schema(type)

    with {:ok, base} <- Params.revision(params),
         {:ok, params} <- decode_body(type, params) do
      Result.transact(fn ->
        with {:ok, row} <- locked_live(schema, id),
             {:ok, list} <- Lists.locked_live_list(row.list_id),
             access = Tree.lock_access([list]),
             me = Access.member(access, row.list_id, user.id),
             :ok <- may_change(type, row, me, user, params),
             :ok <- Params.check_revision(row, base),
             {:ok, changeset} <- write_changeset(type, list, row, params, :update),
             changeset = Ecto.Changeset.change(changeset, extra),
             {:ok, _} <- update_row(changeset) do
          users = Tree.bump_lists([row.list_id], access, %{rows: [{schema, id}]})
          row = Repo.get!(schema, id)
          %Result{value: row, changes: [row], users: users}
        end
      end)
    end
  end

  def delete(%User{} = user, type, id, params) do
    schema = schema(type)

    with {:ok, base} <- Params.revision(params) do
      Result.transact(fn ->
        with {:ok, row} <- locked_live(schema, id),
             {:ok, list} <- Lists.locked_live_list(row.list_id),
             access = Tree.lock_access([list]),
             me = Access.member(access, row.list_id, user.id),
             :ok <- may_delete(type, row, me, user),
             :ok <- Params.check_revision(row, base) do
          Repo.update_all(where(schema, id: ^id), set: [deleted_at: DateTime.utc_now()])
          users = Tree.bump_lists([row.list_id], access, %{rows: [{schema, id}]})
          row = Repo.get!(schema, id)
          %Result{value: row, changes: [row], users: users}
        end
      end)
    end
  end

  # Who may change what: notes and files need write access; a comment can only
  # be edited by its author.
  defp may_change(:comment, row, me, user, _params) do
    cond do
      row.author_id == user.id and Permissions.can?(me, :comment) -> :ok
      Permissions.can?(me, :read) -> {:error, :forbidden}
      true -> {:error, :not_found}
    end
  end

  defp may_change(_type, _row, me, _user, _params), do: Lists.authorize(me, :write_tasks)

  # Comments: the author, or someone who manages members, can delete.
  defp may_delete(:comment, row, me, user) do
    cond do
      row.author_id == user.id and Permissions.can?(me, :comment) -> :ok
      Permissions.can?(me, :manage_members) -> :ok
      Permissions.can?(me, :read) -> {:error, :forbidden}
      true -> {:error, :not_found}
    end
  end

  defp may_delete(_type, _row, me, _user), do: Lists.authorize(me, :write_tasks)

  # ── Reads ────────────────────────────────────────────────────────────────

  # Access is checked inside the one query (Reads.readable_list_ids/1): a walk asks this of every kind of child.
  def revisions(%User{} = user, type, list_id) do
    user
    |> readable_query(type)
    |> where([r], r.list_id == ^list_id)
    |> select([r], %{id: r.id, revision: r.revision})
    |> Repo.all()
  end

  @doc """
  Every live child of a list with its revision, by kind (the API path: "tasks", "notes",
  "comments", "files", "subtasks", "item_links", "links", "pages"; each kind always present, and
  "messages" when the list chat is on, `Wx.Messages`): what a walk compares, in one query instead
  of one for each kind. Empty when the user can't read the list.
  """
  def list_revisions(user, list_id, opts \\ [])
  def list_revisions(_user, :none, _opts), do: Map.new(kinds(), &{&1, []})

  def list_revisions(%User{id: user_id} = user, list_id, opts) do
    # With `trash: true`, also what's in the Trash (Wx.Trash): the to-dos as "trash", what's in them with the rest.
    trash = if opts[:trash], do: Repo.all(Wx.Trash.task_ids(list_id)), else: []
    readable = Reads.readable_list_ids(user_id)

    tasks =
      from t in Task,
        join: l in Wx.List,
        on: l.id == t.list_id and is_nil(l.deleted_at),
        where: t.list_id == ^list_id and is_nil(t.deleted_at) and t.list_id in subquery(readable),
        select: %{kind: type(^"tasks", :string), id: t.id, revision: t.revision}

    trashed =
      from t in Task,
        join: l in Wx.List,
        on: l.id == t.list_id and is_nil(l.deleted_at),
        where: t.id in ^trash and t.list_id in subquery(readable),
        select: %{kind: type(^"trash", :string), id: t.id, revision: t.revision}

    tasks = if trash == [], do: tasks, else: union_all(tasks, ^trashed)

    query =
      Enum.reduce(@types, tasks, fn type, query ->
        kind = path(type)

        children =
          from r in schema(type),
            join: t in Task,
            on: t.id == r.task_id and (is_nil(t.deleted_at) or t.id in ^trash),
            where: r.list_id == ^list_id and is_nil(r.deleted_at) and r.list_id in subquery(readable),
            select: %{kind: type(^kind, :string), id: r.id, revision: r.revision}

        union_all(query, ^children)
      end)

    query =
      if Wx.Messages.on?() do
        messages = from m in Wx.Messages.readable(user), where: m.list_id == ^list_id, select: %{kind: type(^"messages", :string), id: m.id, revision: m.revision}
        union_all(query, ^messages)
      else
        query
      end

    rows = Repo.all(query) |> Enum.group_by(& &1.kind, &%{id: &1.id, revision: &1.revision})
    kinds = if opts[:trash], do: ["trash" | kinds()], else: kinds()
    Map.new(kinds, &{&1, Map.get(rows, &1, [])})
  end

  defp kinds, do: ["tasks" | Enum.map(@types, &path/1)] ++ if(Wx.Messages.on?(), do: ["messages"], else: [])

  @doc "The API path of a kind of child."
  def path(:note), do: "notes"
  def path(:comment), do: "comments"
  def path(:file), do: "files"
  def path(:subtask), do: "subtasks"
  def path(:item_link), do: "item_links"
  def path(:link), do: "links"
  def path(:page), do: "pages"

  def by_ids(%User{} = user, type, ids, opts \\ []) do
    user |> readable_query(type, opts) |> where([r], r.id in ^ids) |> Repo.all()
  end

  defp readable_query(%User{id: user_id} = user, type, opts \\ []) do
    user |> live_query(type, opts[:trash] == true) |> where([r], r.list_id in subquery(Reads.readable_list_ids(user_id)))
  end

  def for_task(%User{} = user, type, task_id) do
    user |> readable_query(type) |> where([r], r.task_id == ^task_id) |> order_by(:id) |> Repo.all()
  end

  # Live rows whose to-do is live (or in the Trash, when asked).
  defp live_query(_user, type, trash?) do
    from r in schema(type),
      join: t in Task,
      on: t.id == r.task_id and (is_nil(t.deleted_at) or ^trash?),
      where: is_nil(r.deleted_at),
      order_by: r.id
  end

  # ── Moving with a to-do ──────────────────────────────────────────────────

  @doc "Locks a to-do's children (in the global order: after tasks, before lists)."
  def lock_children(task_id) do
    for type <- @types do
      ids =
        schema(type)
        |> where([r], r.task_id == ^task_id)
        |> order_by(:id)
        |> lock("FOR NO KEY UPDATE")
        |> select([r], r.id)
        |> Repo.all()

      {schema(type), ids}
    end
  end

  @doc "Moves locked children to the to-do's new list. Returns rows to bump."
  def move_children(children, new_list_id) do
    Enum.flat_map(children, fn {schema, ids} ->
      Repo.update_all(where(schema, [r], r.id in ^ids), set: [list_id: new_list_id])
      Enum.map(ids, &{schema, &1})
    end)
  end

  # ── Helpers ──────────────────────────────────────────────────────────────

  defp write_changeset(type, _list, row, params, :create), do: {:ok, schema(type).create_changeset(row, params)}
  defp write_changeset(type, _list, row, params, _action), do: {:ok, schema(type).changeset(row, params)}

  # A link's other item must be a live item in the same list, or in another list
  # the person making the link can open right now (an accepted member, directly or
  # through its shared folder; their Inbox). Nothing is checked again later: if
  # they lose access, the link shows as unavailable. The other item's list is kept
  # (`other_list_id`), from the server's rows, never from what the client said.
  # Missing, deleted and unseeable get the same answer, so nothing can be probed.
  defp other_item_visible(:item_link, base, %{"other_task_id" => other}, list_id, user) when is_binary(other) do
    target = Wx.UUIDv7.valid?(other) && Repo.one(from t in Task, where: t.id == ^other and is_nil(t.deleted_at), select: t.list_id)

    cond do
      target == list_id -> {:ok, %{base | other_list_id: list_id}}
      is_binary(target) and Reads.membership_in_list(user, target) != nil -> {:ok, %{base | other_list_id: target}}
      true -> {:error, {:invalid, "the other item must be in a list you can see"}}
    end
  end

  defp other_item_visible(:item_link, _base, _params, _list_id, _user), do: {:error, {:invalid, "other_task_id is required"}}
  defp other_item_visible(_type, base, _params, _list_id, _user), do: {:ok, base}

  # One live page per to-do. A second create (another device made one first)
  # gets a 409 with the page that's there, so the client merges into that one.
  defp no_other_page(:page, task_id) do
    case Repo.one(from p in Wx.Page, where: p.task_id == ^task_id and is_nil(p.deleted_at)) do
      nil -> :ok
      page -> {:error, {:conflict, page}}
    end
  end

  defp no_other_page(_type, _task_id), do: :ok

  defp decode_body(type, %{"body" => body} = params) when type in [:note, :page] and is_binary(body) do
    case Base.decode64(body) do
      {:ok, bytes} -> {:ok, Map.put(params, "body", bytes)}
      :error -> {:error, {:invalid, "body must be base64"}}
    end
  end

  defp decode_body(_type, params), do: {:ok, params}

  # A page's create locks its to-do for writing, so two creates for the same
  # to-do take turns and the second one sees the first (one page per to-do).
  defp lock_task(:page, task_id), do: Task |> where(id: ^task_id) |> lock("FOR NO KEY UPDATE") |> Repo.one()
  # Any other create shares the lock (two people can comment at once), but waits for
  # a move or delete of the to-do, so it reads the list the to-do ends up in.
  defp lock_task(_type, task_id), do: Task |> where(id: ^task_id) |> lock("FOR SHARE") |> Repo.one()

  defp locked_live(schema, id) do
    case Wx.UUIDv7.valid?(id) && schema |> where(id: ^id) |> lock("FOR NO KEY UPDATE") |> Repo.one() do
      %{deleted_at: nil} = row -> {:ok, row}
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
