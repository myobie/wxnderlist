defmodule Wx.Pages do
  @moduledoc """
  A to-do's page, written on the server (the web's detail page, duplicating a
  list, restoring a backup). It behaves like a client: edit the Automerge
  document with page ops (`Wx.Automerge.page_apply/2`), send it with the
  revision it read, and on a 409 merge the current document in and resend.
  Writes go through `Wx.Api.Router`, so permissions, the one-page-per-to-do
  rule, bumps, history and live updates are the usual ones.

  The rows and their sync live in `Wx.ListItems` (type `:page`); the rules
  for drawing the blocks and the `plain_text` projection in `Wx.PageBlocks`.
  """

  import Ecto.Query
  alias Wx.{Automerge, ListItems, PageBlocks, Repo}
  alias Wx.Api.Router

  @retries 3

  @doc "The to-do's live page the user can see, or nil."
  def for_task(user, task_id) do
    user |> ListItems.for_task(:page, task_id) |> List.first()
  end

  @doc "The to-do's live subtasks, files and links, as `Wx.PageBlocks` takes them. Doesn't check who asks: what's shown to someone uses `children/2`."
  def children(task_id) do
    live = fn schema -> Repo.all(from r in schema, where: r.task_id == ^task_id and is_nil(r.deleted_at)) end
    %{subtasks: live.(Wx.Subtask), files: live.(Wx.Attachment), links: live.(Wx.Link)}
  end

  @doc "`children/1` for someone who has joined the to-do's list; for anyone else, none."
  def children(user, task_id) do
    list_id = task_id && Repo.one(from t in Wx.Task, where: t.id == ^task_id and is_nil(t.deleted_at), select: t.list_id)
    if list_id && Wx.Sync.Reads.member_of_list?(user, list_id), do: children(task_id), else: %{subtasks: [], files: [], links: []}
  end

  @doc "The page's blocks (no page: none)."
  def blocks(nil), do: []
  def blocks(%{body: body}), do: Automerge.page_blocks(body)

  @doc "What the page draws, as `Wx.PageBlocks.draw/2` gives it (no page draws like an empty one)."
  def draw(user, task_id), do: PageBlocks.draw(blocks(for_task(user, task_id)), children(task_id))

  @doc """
  Makes the to-do's page holding `blocks`. If it already has one (someone
  made it first), my blocks go at its end, without the ones for rows it
  already places.
  """
  def create(user, task_id, blocks) do
    body = Automerge.page_new(blocks)

    case post(user, task_id, body) do
      {:ok, page} ->
        {:ok, page}

      {:conflict, current} ->
        have = Automerge.page_blocks(Base.decode64!(current.body)) |> Enum.map(&ref_key/1) |> MapSet.new()
        mine = Enum.reject(blocks, &(ref_key(&1) && MapSet.member?(have, ref_key(&1))))
        edit(user, current.id, [%{"op" => "append", "blocks" => mine}])

      {:error, message} ->
        {:error, message}
    end
  end

  @doc """
  Writes `text` at the end of the to-do's page, as `wx page write` does, the
  way typing it would turn out (`Wx.PageBlocks.writing/4`): "[ ] title" lines
  make subtasks and addresses on their own links, placed where they were
  written. No page yet: makes one.
  """
  def write_at_end(user, task_id, text) do
    page = for_task(user, task_id)
    blocks = blocks(page)
    unplaced = for %{"placed" => false, "kind" => kind, "id" => ref} <- PageBlocks.draw(blocks, children(task_id)), do: {kind, ref}
    {ops, rows} = PageBlocks.writing(text, blocks, unplaced)

    with :ok <- make_rows(user, task_id, rows) do
      cond do
        ops == [] -> {:ok, page}
        page -> edit(user, page.id, ops)
        true -> create(user, task_id, Enum.flat_map(ops, & &1["blocks"]))
      end
    end
  end

  @doc """
  Writes `text` as a paragraph at the top of the to-do's page (the rest of a title that was too long,
  `Wx.Task.split_title/1`). No page yet: makes one. Nil: nothing to write.
  """
  def write_at_start(_user, _task_id, nil), do: {:ok, nil}

  def write_at_start(user, task_id, text) do
    block = PageBlocks.text_block(text)

    case for_task(user, task_id) do
      nil -> create(user, task_id, [block])
      page -> edit(user, page.id, [%{"op" => "insert", "after" => nil, "block" => block}])
    end
  end

  @doc """
  Gives the rows no block on the to-do's page places their blocks, at its end,
  in the order they're drawn: nothing moves on the page, and each is placed from
  then on (the add_subtask tool, after making the row; `wx subtask add` does the
  same, `SyncEngine.placeAtEndOfPage`). No page yet: makes one.
  """
  def place_at_end(user, task_id) do
    page = for_task(user, task_id)
    blocks = for %{"placed" => false, "kind" => kind, "id" => ref} <- draw(user, task_id), do: PageBlocks.block(kind, ref)

    cond do
      blocks == [] -> {:ok, page}
      page -> edit(user, page.id, [%{"op" => "append", "blocks" => blocks}])
      true -> create(user, task_id, blocks)
    end
  end

  # The subtasks and links writing places, at the end of the to-do's.
  defp make_rows(user, task_id, rows) do
    Enum.reduce_while(rows, :ok, fn row, :ok ->
      case make_row(user, task_id, row) do
        {:ok, _} -> {:cont, :ok}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
  end

  defp make_row(user, task_id, %{"kind" => "subtask", "id" => id, "title" => title, "completed" => completed}) do
    last = Repo.one(from s in Wx.Subtask, where: s.task_id == ^task_id and is_nil(s.deleted_at), select: max(s.position))
    params = %{"id" => id, "task_id" => task_id, "title" => title, "completed" => completed, "position" => Wx.FractionalIndex.key_between!(last, nil)}
    Wx.Web.api(user, "POST", "subtasks", params)
  end

  defp make_row(user, task_id, %{"kind" => "link", "id" => id, "url" => url}) do
    last = Repo.one(from l in Wx.Link, where: l.task_id == ^task_id and is_nil(l.deleted_at), select: max(l.position))
    Wx.Web.api(user, "POST", "links", %{"id" => id, "task_id" => task_id, "url" => url, "position" => Wx.FractionalIndex.key_between!(last, nil)})
  end

  @doc """
  Replaces `old` with `new` on the to-do's page, as `wx page replace` does,
  when `old` is in its writing exactly once (`Wx.PageBlocks.replace/3`).
  Otherwise nothing is written: `{:error, reason, count}`.
  """
  def replace(user, task_id, old, new) do
    page = for_task(user, task_id)

    with {:ok, ops} <- PageBlocks.replace(blocks(page), old, new), do: edit(user, page.id, ops)
  end

  @doc "Applies page ops (fixtures/pages.json, `edits`) to the stored page and saves it, merging on a conflict."
  def edit(user, page_id, ops) do
    case ListItems.by_ids(user, :page, [page_id]) do
      [page] -> save_if_changed(user, page, Automerge.page_apply(page.body, ops))
      [] -> {:error, "No page #{page_id}"}
    end
  end

  @doc """
  Removes the blocks that point at a row (after it's deleted). No page, or no
  such block: nothing is written.
  """
  def remove_row(user, task_id, row_id) do
    page = for_task(user, task_id)

    case page && PageBlocks.blocks_for(blocks(page), row_id) do
      blocks when is_list(blocks) and blocks != [] -> edit(user, page.id, Enum.map(blocks, &%{"op" => "remove", "block" => &1["id"]}))
      _ -> {:ok, page}
    end
  end

  @doc """
  The body with every block's `ref` rewritten by `fun.(ref)` (`set_ref`);
  when it returns nil the block goes (`remove`). Used when rows get new ids
  (a restored backup, a copied list). Old `note` blocks go too.
  """
  def remap(body, fun) do
    ops =
      for %{"ref" => ref, "id" => id} = block <- Automerge.page_blocks(body), block["kind"] in ["note" | PageBlocks.kinds()] do
        ref = if block["kind"] == "note", do: nil, else: ref

        case ref && (fun.(ref) || fun.(String.downcase(ref))) do
          nil -> %{"op" => "remove", "block" => id}
          ^ref -> nil
          new -> %{"op" => "set_ref", "block" => id, "ref" => new}
        end
      end

    Automerge.page_apply(body, Enum.reject(ops, &is_nil/1))
  end

  @doc """
  The page as it is now, to edit from: `%{page_id, body}` (the document's
  bytes), or nil when the to-do has no page yet.
  """
  def base(user, task_id) do
    case for_task(user, task_id) do
      nil -> nil
      page -> %{page_id: page.id, body: page.body}
    end
  end

  @doc """
  Writes `ops`, made from `base` (`base/2` when editing began), so only what
  changed since then is written: my ops go on top of the base document and
  that is merged into the stored page, so an edit someone made meanwhile
  stays. Returns `{:ok, next_base}`, where the next save of the same editing
  starts from (so each save adds only what's new). The web's detail page.

  No page yet: ops that leave only blank text write nothing, others make the
  page. A page made elsewhere while this one was being written: my ops go on
  that one.
  """
  def write_from(user, task_id, base, ops) do
    page = for_task(user, task_id)

    cond do
      page && base && base.page_id == page.id ->
        ours = Automerge.page_apply(base.body, ops)
        merged = Automerge.merge(page.body, ours)
        with {:ok, _} <- save_if_changed(user, page, merged), do: {:ok, %{page_id: page.id, body: ours}}

      page ->
        with {:ok, _} <- save_if_changed(user, page, Automerge.page_apply(page.body, ops)), do: {:ok, base(user, task_id)}

      true ->
        body = Automerge.page_apply("", ops)

        if Enum.all?(Automerge.page_blocks(body), &(&1["kind"] == "text" and String.trim(&1["text"]) == "")) do
          {:ok, nil}
        else
          case post(user, task_id, body) do
            {:ok, _} -> {:ok, base(user, task_id)}
            {:conflict, current} -> with {:ok, _} <- edit(user, current.id, ops), do: {:ok, base(user, task_id)}
            {:error, message} -> {:error, message}
          end
        end
    end
  end

  @doc "Deletes the page (its subtasks, files and links stay)."
  def delete(user, page_id) do
    case ListItems.by_ids(user, :page, [page_id]) do
      [page] ->
        case Router.call("DELETE", "pages/#{page.id}", %{"revision" => page.revision}, user) do
          {:ok, %{object: page}} -> {:ok, page}
          {:error, _status, body} -> {:error, message(body)}
        end

      [] ->
        {:error, "No page #{page_id}"}
    end
  end

  defp post(user, task_id, body) do
    params = %{"id" => Wx.UUIDv7.generate(), "task_id" => task_id, "body" => Base.encode64(body), "plain_text" => plain_text(task_id, body)}

    case Router.call("POST", "pages", params, user) do
      {:ok, %{object: page}} -> {:ok, page}
      {:error, 409, %{current: current}} -> {:conflict, current}
      {:error, _status, body} -> {:error, message(body)}
    end
  end

  defp save_if_changed(user, page, body) do
    if Automerge.page_blocks(body) == Automerge.page_blocks(page.body), do: {:ok, page}, else: save(user, page, body, @retries)
  end

  defp save(user, page, body, tries) do
    params = %{"revision" => page.revision, "body" => Base.encode64(body), "plain_text" => plain_text(page.task_id, body)}

    case Router.call("PUT", "pages/#{page.id}", params, user) do
      {:ok, %{object: page}} ->
        {:ok, page}

      {:error, 409, %{current: current}} when tries > 0 ->
        # Someone saved in between: keep both edits and try again.
        merged = Automerge.merge(Base.decode64!(current.body), body)
        save(user, %{page | revision: current.revision}, merged, tries - 1)

      {:error, _status, body} ->
        {:error, message(body)}
    end
  end

  defp plain_text(task_id, body), do: PageBlocks.plain_text(Automerge.page_blocks(body), children(task_id))

  defp ref_key(%{"kind" => kind, "ref" => ref}) when is_binary(ref), do: {kind, String.downcase(ref)}
  defp ref_key(_block), do: nil

  defp message(%{message: m}), do: m
  defp message(%{error: e}), do: to_string(e)
  defp message(_), do: "That couldn't be saved."
end
