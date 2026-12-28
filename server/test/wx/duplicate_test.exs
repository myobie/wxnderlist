defmodule Wx.DuplicateTest do
  use Wx.DataCase, async: true

  import Ecto.Query
  import Wx.SyncHelpers
  alias Wx.Api.Router

  test "copies open to-dos in order with stars, dates, repeats, subtasks and pages; not notes, members or completed" do
    ann = user!("ann")
    bob = user!("bob")
    list = list!(ann, "Packing")
    share!(ann, list, bob)
    a = task!(ann, list, "passport", %{"starred" => true, "due_date" => "2026-12-01"})
    _b = task!(ann, list, "water plants", %{"recurrence_type" => "week", "recurrence_interval" => 2})
    done = task!(ann, list, "old thing")
    {:ok, _} = Router.call("PUT", "tasks/#{done.id}", %{"revision" => reload(done).revision, "completed" => true}, ann)
    {:ok, %{object: sub}} = Router.call("POST", "subtasks", %{"id" => Wx.UUIDv7.generate(), "task_id" => a.id, "title" => "check expiry", "position" => "a0"}, ann)
    # An old note row, placed on the page by a note block: neither is copied.
    {:ok, note} = Wx.Notes.add(ann, a.id, "an old note")
    old_note_block = %{"id" => Wx.UUIDv7.generate(), "kind" => "note", "ref" => note.id}
    {:ok, _} = Wx.Pages.create(ann, a.id, [Wx.PageBlocks.text_block("Take both"), Wx.PageBlocks.block("subtask", sub.id), old_note_block])

    new_id = Wx.UUIDv7.generate()
    {:ok, %{object: copy, tasks: 2}} = Router.call("POST", "lists/#{list.id}/duplicate", %{"id" => new_id}, bob)
    assert copy.id == new_id and copy.title == "Packing (copy)"

    tasks = Wx.Web.tasks(bob, {:list, new_id})
    assert Enum.map(tasks, & &1.title) == ["passport", "water plants"]
    [p, w] = tasks
    assert p.starred and p.due_date == ~D[2026-12-01]
    assert w.recurrence_type == "week" and w.recurrence_interval == 2
    assert [] = Wx.Repo.all(from n in Wx.Note, where: n.task_id == ^p.id)
    assert [%{id: copied_sub, title: "check expiry"}] = Wx.Repo.all(from s in Wx.Subtask, where: s.task_id == ^p.id)
    assert [%{"kind" => "text", "text" => "Take both"}, %{"kind" => "subtask", "ref" => ^copied_sub}] = Wx.Pages.blocks(Wx.Pages.for_task(bob, p.id))
    # Bob owns the copy alone.
    assert [%{user_id: uid, role: "owner"}] = Wx.Sync.Reads.memberships_for_list(bob, new_id)
    assert uid == bob.id
  end

  test "pages and links in the list stay pages and links; files aren't copied" do
    ann = user!("ann")
    list = list!(ann, "Trip")
    page = task!(ann, list, "Notes", %{"kind" => "page", "starred" => true})
    {:ok, _} = Wx.Pages.create(ann, page.id, [Wx.PageBlocks.text_block("Bring cash")])
    task!(ann, list, "The hotel", %{"kind" => "link", "url" => "https://example.com/hotel"})
    task!(ann, list, "ticket.pdf", %{"kind" => "file"})
    task!(ann, list, "pack")
    new_id = Wx.UUIDv7.generate()
    {:ok, %{tasks: 3}} = Router.call("POST", "lists/#{list.id}/duplicate", %{"id" => new_id}, ann)

    copies = Wx.Web.tasks(ann, {:list, new_id})
    assert Enum.map(copies, &{&1.title, &1.kind, &1.url, &1.starred}) == [
             {"Notes", "page", nil, true},
             {"The hotel", "link", "https://example.com/hotel", false},
             {"pack", "todo", nil, false}
           ]
    assert [%{"text" => "Bring cash"}] = Wx.Pages.blocks(Wx.Pages.for_task(ann, hd(copies).id))
  end

  test "you can only duplicate lists you can see" do
    ann = user!("ann")
    eve = user!("eve")
    list = list!(ann, "Secret")
    assert {:error, 404, _} = Router.call("POST", "lists/#{list.id}/duplicate", %{"id" => Wx.UUIDv7.generate(), "title" => "Mine now"}, eve)
  end

  describe "the same request again (its answer was lost)" do
    setup do
      ann = user!("ann")
      list = list!(ann, "Packing")
      task = task!(ann, list, "passport")
      task!(ann, list, "socks")
      {:ok, %{object: sub}} = Router.call("POST", "subtasks", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "title" => "check expiry", "position" => "a0"}, ann)
      {:ok, _} = Router.call("POST", "links", %{"id" => Wx.UUIDv7.generate(), "task_id" => task.id, "url" => "https://example.com", "position" => "a1"}, ann)
      {:ok, _} = Wx.Pages.create(ann, task.id, [Wx.PageBlocks.text_block("Take both"), Wx.PageBlocks.block("subtask", sub.id)])
      copy_id = Wx.UUIDv7.generate()
      {:ok, ann: ann, list: list, copy_id: copy_id, again: fn -> Router.call("POST", "lists/#{list.id}/duplicate", %{"id" => copy_id}, ann) end}
    end

    defp copied(user, list_id) do
      for t <- Wx.Web.tasks(user, {:list, list_id}) do
        count = &Wx.Repo.aggregate(from(r in &1, where: r.task_id == ^t.id and is_nil(r.deleted_at)), :count)
        {t.title, count.(Wx.Subtask), count.(Wx.Link), length(Wx.Pages.blocks(Wx.Pages.for_task(user, t.id)))}
      end
    end

    @whole [{"passport", 1, 1, 2}, {"socks", 0, 0, 0}]

    test "makes no second copies", c do
      assert {:ok, %{tasks: 2}} = c.again.()
      assert copied(c.ann, c.copy_id) == @whole
      assert {:ok, %{tasks: 2}} = c.again.()
      assert copied(c.ann, c.copy_id) == @whole
    end

    test "finishes a copy that stopped halfway", c do
      {:ok, _} = c.again.()
      # As if the server had stopped after the first to-do's subtask: the rest was never made.
      [passport, socks] = Wx.Web.tasks(c.ann, {:list, c.copy_id})
      for schema <- [Wx.Link, Wx.Page], do: Wx.Repo.delete_all(from r in schema, where: r.task_id == ^passport.id)
      Wx.Repo.delete_all(from t in Wx.Task, where: t.id == ^socks.id)
      {:ok, _} = c.again.()
      assert copied(c.ann, c.copy_id) == @whole
    end

    test "leaves alone what you did with the copy meanwhile", c do
      {:ok, _} = c.again.()
      [passport, socks] = Wx.Web.tasks(c.ann, {:list, c.copy_id})
      {:ok, _} = Router.call("PUT", "tasks/#{passport.id}", %{"revision" => reload(passport).revision, "title" => "both passports"}, c.ann)
      {:ok, _} = Router.call("DELETE", "tasks/#{socks.id}", %{"revision" => reload(socks).revision}, c.ann)
      {:ok, _} = c.again.()
      assert copied(c.ann, c.copy_id) == [{"both passports", 1, 1, 2}]
    end

    test "sent twice at once, makes one copy", c do
      assert [{:ok, {:ok, %{tasks: 2}}}, {:ok, {:ok, %{tasks: 2}}}] = Task.async_stream(1..2, fn _ -> c.again.() end) |> Enum.to_list()
      assert copied(c.ann, c.copy_id) == @whole
    end
  end
end
