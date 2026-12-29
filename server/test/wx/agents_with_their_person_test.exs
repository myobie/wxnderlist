defmodule Wx.AgentsWithTheirPersonTest do
  @moduledoc "An agent is on a list or shared folder only while its person is, and never with more access."
  use Wx.DataCase, async: true

  import Wx.SyncHelpers
  alias Wx.Api.Router
  alias Wx.{Agents, FolderMembership, ListMembership, UUIDv7}

  defp agent!(owner, name \\ "Helper") do
    {:ok, agent} = Agents.create_identity(owner, name, nil)
    agent
  end

  defp old!(schema, attrs), do: Repo.insert!(struct(schema, [id: UUIDv7.generate(), sidebar_position: "a0"] ++ attrs))

  for {kind, path, key, schema} <- [
        {"list", "list_memberships", :list_id, ListMembership},
        {"shared folder", "folder_memberships", :shared_folder_id, FolderMembership}
      ] do
    describe "a #{kind}:" do
      setup do
        ann = user!("ann")
        bob = user!("bob")
        {id, list} = place(unquote(key), ann)
        m = on!(unquote(path), unquote(key), id, ann, bob, "editor")
        agent = agent!(bob)
        {:ok, %{object: am}} = add(unquote(path), unquote(key), id, agent, bob)
        %{ann: ann, bob: bob, agent: agent, id: id, list: list, m: m.id, am: am.id, task: task!(ann, list, "Tent")}
      end

      defp live(unquote(schema) = s, id), do: Repo.all(from m in s, where: field(m, ^unquote(key)) == ^id and is_nil(m.deleted_at), select: {m.user_id, m.role}) |> Map.new()

      test "someone removed takes their agents with them, so they can't read or write through one", c do
        # Read and write, as the agent.
        assert {:ok, %{objects: [_]}} = Router.call("GET", "tasks", %{"list_id" => c.list.id}, c.agent)
        {:ok, _} = remove(unquote(path), unquote(schema), c.m, c.ann)

        assert {:ok, %{objects: []}} = Router.call("GET", "tasks", %{"list_id" => c.list.id}, c.agent)
        assert {:ok, %{objects: []}} = Router.call("GET", "lists", %{"ids" => [c.list.id]}, c.agent)
        assert {:error, 404, _} = Router.call("POST", "tasks", %{"id" => UUIDv7.generate(), "list_id" => c.list.id, "title" => "Still here"}, c.agent)
        assert {:error, 404, _} = Router.call("PUT", "tasks/#{c.task.id}", %{"revision" => reload(c.task).revision, "title" => "Mine"}, c.agent)
        assert live(unquote(schema), c.id) == %{c.ann.id => "owner"}
      end

      test "leaving takes them too, whoever added them and waiting ones as well; other people's stay", c do
        second = agent!(c.bob, "Second")
        {:ok, _} = add(unquote(path), unquote(key), c.id, second, c.ann)
        third = agent!(c.bob, "Third")
        old!(unquote(schema), [{unquote(key), c.id}, user_id: third.id, role: "editor", status: "pending"])
        anns = agent!(c.ann, "Ann's")
        {:ok, _} = add(unquote(path), unquote(key), c.id, anns, c.ann)

        {:ok, _} = remove(unquote(path), unquote(schema), c.m, c.bob)
        assert live(unquote(schema), c.id) == %{c.ann.id => "owner", anns.id => "editor"}
      end

      test "your own agent is yours to take off, whatever your role; someone else's isn't", c do
        anns = agent!(c.ann, "Ann's")
        {:ok, %{object: theirs}} = add(unquote(path), unquote(key), c.id, anns, c.ann)
        assert {:error, 403, _} = remove(unquote(path), unquote(schema), theirs.id, c.bob)
        # An editor's own.
        {:ok, _} = remove(unquote(path), unquote(schema), c.am, c.bob)
        assert live(unquote(schema), c.id) == %{c.ann.id => "owner", c.bob.id => "editor", anns.id => "editor"}
      end

      test "each row moves once, and everyone hears of it once", c do
        cat = user!("cat")
        on!(unquote(path), unquote(key), c.id, c.ann, cat, "viewer")
        for u <- [c.ann, c.bob, c.agent, cat], do: Phoenix.PubSub.subscribe(Wx.PubSub, Wx.Api.Broadcast.topic(u.id))
        target = if unquote(key) == :list_id, do: reload(c.list), else: Repo.get!(Wx.SharedFolder, c.id)
        gone = [Repo.get!(unquote(schema), c.m), Repo.get!(unquote(schema), c.am)]
        roots = Enum.map([c.ann, c.bob, c.agent, cat], &root!/1)

        {:ok, %{changes: changes}} =
          assert_bumped([target | gone] ++ roots ++ [c.task], [target | gone] ++ roots, fn -> remove(unquote(path), unquote(schema), c.m, c.ann) end)

        assert Enum.sort(Enum.map(changes, & &1.id)) == Enum.sort([c.m, c.am])
        assert Enum.all?(changes, & &1.deleted_at)
        for _ <- 1..4, do: assert_receive({:wx_change, %{objects: [_, _]}})
        refute_receive {:wx_change, _}, 20
        assert Repo.all(Oban.Job) |> Enum.reject(&(&1.args["kind"] in ["invited_list", "invited_folder"])) == []
      end

      test "their to-dos stay as they are when an agent is removed by itself", c do
        {:ok, _} = Router.call("PUT", "tasks/#{c.task.id}", %{"revision" => reload(c.task).revision, "assignee_id" => c.agent.id}, c.bob)
        {:ok, _} = remove(unquote(path), unquote(schema), c.m, c.ann)
        assert Wx.AgentWork.waiting(c.agent) == []
        # As for anyone removed: the next change to it clears who it was assigned to.
        assert reload(c.task).assignee_id == c.agent.id
        {:ok, %{object: t}} = Router.call("PUT", "tasks/#{c.task.id}", %{"revision" => reload(c.task).revision, "starred" => true}, c.ann)
        assert {t.assignee_id, t.agent_claimed} == {nil, false}
      end

      test "somewhere else they share stays theirs, and their agent's", c do
        {other, list} = place(if(unquote(key) == :list_id, do: :shared_folder_id, else: :list_id), c.ann)
        {path, key} = if unquote(key) == :list_id, do: {"folder_memberships", :shared_folder_id}, else: {"list_memberships", :list_id}
        on!(path, key, other, c.ann, c.bob, "editor")
        {:ok, _} = add(path, key, other, c.agent, c.bob)
        {:ok, _} = remove(unquote(path), unquote(schema), c.m, c.ann)

        for u <- [c.bob, c.agent] do
          refute Wx.Sync.Reads.readable_list?(u, c.list.id)
          assert Wx.Sync.Reads.member_of_list?(u, list.id)
        end
      end

      test "given less access, they keep their agents, with no more than they have", c do
        {:ok, %{changes: changes}} = role(unquote(path), unquote(schema), c.m, "commenter", c.ann)
        assert length(changes) == 2
        assert live(unquote(schema), c.id) == %{c.ann.id => "owner", c.bob.id => "commenter", c.agent.id => "commenter"}
        # More access doesn't give the agent more.
        {:ok, %{changes: [_]}} = role(unquote(path), unquote(schema), c.m, "admin", c.ann)
        assert live(unquote(schema), c.id)[c.agent.id] == "commenter"

        {:ok, _} = role(unquote(path), unquote(schema), c.am, "viewer", c.ann)
        {:ok, %{changes: [_]}} = role(unquote(path), unquote(schema), c.m, "editor", c.ann)
        assert {:error, 422, %{message: "An agent can't" <> _}} = role(unquote(path), unquote(schema), c.am, "admin", c.ann)
        assert {:error, 422, _} = Router.call("PUT", "#{unquote(path)}/#{c.am}", %{"revision" => Repo.get!(unquote(schema), c.am).revision, "can_invite" => true}, c.ann)
        assert live(unquote(schema), c.id)[c.agent.id] == "viewer"
      end

      test "an agent can't be on it without its person, however it's added", c do
        link = fn -> {:ok, %{link: l}} = Router.call("POST", "invite_links", %{Atom.to_string(unquote(key)) => c.id}, c.ann); l.token end
        {:ok, _} = remove(unquote(path), unquote(schema), c.m, c.ann)

        # By its person, by its address, by a link, and by an invitation from before.
        assert {:error, 404, _} = add(unquote(path), unquote(key), c.id, c.agent, c.bob)
        by_email = %{"id" => UUIDv7.generate(), Atom.to_string(unquote(key)) => c.id, "email" => c.agent.email}
        assert {:error, 422, %{message: "An agent can only" <> _}} = Router.call("POST", unquote(path), by_email, c.ann)
        assert {:error, 422, _} = Router.call("POST", "invite_links/join", %{"token" => link.()}, c.agent)
        where = if unquote(key) == :list_id, do: %{"list" => c.id}, else: %{"folder" => c.id}
        assert {:error, "An agent can only" <> _} = Wx.MCP.call("invite", Map.put(where, "email", c.agent.email), c.ann)

        waiting = old!(unquote(schema), [{unquote(key), c.id}, user_id: c.agent.id, role: "editor", status: "pending"])
        assert {:error, 422, _} = Router.call("PUT", "#{unquote(path)}/#{waiting.id}", %{"revision" => waiting.revision, "status" => "accepted"}, c.agent)

        # A person who's only invited isn't on it yet.
        old!(unquote(schema), [{unquote(key), c.id}, user_id: c.bob.id, role: "editor", status: "pending"])
        assert {:error, 422, _} = Router.call("PUT", "#{unquote(path)}/#{waiting.id}", %{"revision" => waiting.revision, "status" => "accepted"}, c.agent)
      end

      test "an agent that owned it (from before) doesn't leave it without an owner", c do
        Repo.update_all(where(unquote(schema), id: ^c.am), set: [role: "owner"])
        cat = user!("cat")
        {:ok, _} = add_agent_row(unquote(schema), unquote(key), c.id, agent!(cat))
        Repo.update_all(from(m in unquote(schema), where: field(m, ^unquote(key)) == ^c.id and m.user_id == ^c.ann.id), set: [role: "admin"])
        # Only an owner removes an owner, through its person too.
        assert {:error, 403, _} = remove(unquote(path), unquote(schema), c.m, c.ann)
        {:ok, _} = remove(unquote(path), unquote(schema), c.m, c.bob)
        # A person, never someone's agent.
        assert live(unquote(schema), c.id)[c.ann.id] == "owner"
      end

      test "an owner deleting their account hands it to a person, never to an agent with more access", c do
        {:ok, _} = role(unquote(path), unquote(schema), c.m, "viewer", c.ann)
        Repo.update_all(where(unquote(schema), id: ^c.am), set: [role: "editor"])
        :ok = Wx.Accounts.delete_account(c.ann)
        assert live(unquote(schema), c.id)[c.bob.id] == "owner"
      end

      test "the count of agents left behind", c do
        assert %{unquote(if(key == :list_id, do: :on_lists, else: :on_folders)) => 0, with_more_access: 0} = Agents.left_behind()
        Repo.update_all(where(unquote(schema), id: ^c.am), set: [role: "admin"])
        assert %{with_more_access: 1} = Agents.left_behind()
        Repo.update_all(where(unquote(schema), id: ^c.m), set: [deleted_at: DateTime.utc_now()])
        assert %{unquote(if(key == :list_id, do: :on_lists, else: :on_folders)) => 1, with_more_access: 0} = Agents.left_behind()
      end
    end
  end

  # What an agent makes is its person's, as its lists are.
  test "a shared folder an agent makes is its person's; so is a list it takes out of one" do
    ann = user!("ann")
    agent = agent!(ann)
    id = UUIDv7.generate()
    params = %{"id" => id, "membership_id" => UUIDv7.generate(), "title" => "Trips"}
    {:ok, %{object: %{id: ^id}}} = Router.call("POST", "shared_folders", params, agent)
    assert live(FolderMembership, id) == %{ann.id => "owner", agent.id => "editor"}
    assert {:ok, %{object: %{id: ^id}}} = Router.call("POST", "shared_folders", params, agent)

    {:ok, %{object: list}} = Router.call("POST", "lists", %{"id" => UUIDv7.generate(), "membership_id" => UUIDv7.generate(), "title" => "Oslo", "shared_folder_id" => id}, agent)
    {:ok, %{object: %{shared_folder_id: nil}}} = Router.call("POST", "lists/#{list.id}/move", %{"shared_folder_id" => nil, "membership_id" => UUIDv7.generate()}, agent)
    assert live(ListMembership, list.id) == %{ann.id => "owner", agent.id => "editor"}
    assert %{on_lists: 0, on_folders: 0, with_more_access: 0} = Agents.left_behind()
  end

  test "a list an agent makes for someone else may be without its person, and is counted apart" do
    ann = user!("ann")
    bob = user!("bob")
    agent = agent!(ann)
    list = list!(ann, "Trip")
    share!(ann, list, bob)
    {:ok, _} = add("list_memberships", :list_id, list.id, agent, ann)
    {:ok, %{list: made}} = Agents.make_list_for(agent, bob.id, "Packing")
    assert %{on_lists: 0, made_for_someone: 1, with_more_access: 0} = Agents.left_behind()

    # The person it's for may change what it can do there, but not past editing.
    m = membership!(bob, made)
    {:ok, _} = Router.call("PUT", "list_memberships/#{m.id}", %{"revision" => m.revision, "status" => "accepted"}, bob)
    helper = membership!(agent, made)
    assert {:error, 422, _} = role("list_memberships", ListMembership, helper.id, "admin", bob)
    {:ok, _} = role("list_memberships", ListMembership, helper.id, "viewer", bob)
  end

  # ── Helpers, for lists and folders alike ─────────────────────────────────

  defp place(:list_id, owner) do
    list = list!(owner, "Trip")
    {list.id, list}
  end

  defp place(:shared_folder_id, owner) do
    id = UUIDv7.generate()
    {:ok, _} = Router.call("POST", "shared_folders", %{"id" => id, "title" => "Family", "membership_id" => UUIDv7.generate()}, owner)
    {:ok, %{object: list}} = Router.call("POST", "lists", %{"id" => UUIDv7.generate(), "membership_id" => UUIDv7.generate(), "title" => "Oslo", "shared_folder_id" => id}, owner)
    {id, Repo.get!(Wx.List, list.id)}
  end

  defp on!(path, key, id, owner, user, role) do
    {:ok, %{object: m}} = Router.call("POST", path, %{"id" => UUIDv7.generate(), Atom.to_string(key) => id, "email" => user.email, "role" => role}, owner)
    {:ok, %{object: m}} = Router.call("PUT", "#{path}/#{m.id}", %{"revision" => m.revision, "status" => "accepted"}, user)
    m
  end

  # Its person adds it by id; anyone else by its address.
  defp add(path, key, id, agent, by) do
    who = if agent.owner_id == by.id, do: %{"agent_id" => agent.id}, else: %{"email" => agent.email}
    Router.call("POST", path, Map.merge(who, %{"id" => UUIDv7.generate(), Atom.to_string(key) => id}), by)
  end

  defp add_agent_row(schema, key, id, agent), do: {:ok, old!(schema, [{key, id}, user_id: agent.id, role: "editor", status: "accepted"])}
  defp remove(path, schema, id, by), do: Router.call("DELETE", "#{path}/#{id}", %{"revision" => Repo.get!(schema, id).revision}, by)
  defp role(path, schema, id, role, by), do: Router.call("PUT", "#{path}/#{id}", %{"revision" => Repo.get!(schema, id).revision, "role" => role}, by)
end
