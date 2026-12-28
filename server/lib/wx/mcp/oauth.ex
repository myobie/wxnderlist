defmodule Wx.MCP.OAuth do
  @moduledoc "An authorization can add a connection or replace one after a successful code exchange."
  import Ecto.Query
  import Wx.MCP.Client, only: [random: 0, hash: 1]
  alias Wx.MCP.{Client, Grant, RefreshToken}
  alias Wx.{Repo, User, Agents}
  alias Wx.Sync.Result

  @scopes ~w(wx:read wx:write wx:share offline_access)
  # What a client is told to ask for. Claude asks for exactly the challenge's scopes, so Sharing is
  # here for the person to be offered it; the consent page leaves it unticked.
  @default "wx:read wx:write wx:share"
  # A refresh token used again within this is a retry whose answer got lost (or two of the
  # assistant's servers at once), so it gets the same answer again: never a second line of
  # tokens, which someone with a copy could keep going beside the assistant's own, unseen.
  # Later than this, it's a replay.
  @retry_seconds 60
  def issuer, do: String.trim_trailing(Wx.Emails.url(""), "/")
  def resource, do: issuer() <> "/mcp"

  def metadata do
    %{
      issuer: issuer(),
      authorization_endpoint: issuer() <> "/oauth/authorize",
      token_endpoint: issuer() <> "/oauth/token",
      registration_endpoint: issuer() <> "/oauth/register",
      revocation_endpoint: issuer() <> "/oauth/revoke",
      response_types_supported: ["code"],
      grant_types_supported: ~w(authorization_code refresh_token),
      scopes_supported: @scopes,
      # Off unless this server can fetch them: claude.ai's bot protection answers 403 to servers in
      # data centres (ours on Fly), and Claude registers (registration_endpoint) when this is false.
      client_id_metadata_document_supported: Client.documents?(),
      authorization_response_iss_parameter_supported: true,
      token_endpoint_auth_methods_supported: Client.methods(),
      code_challenge_methods_supported: ["S256"]
    }
  end

  def protected_resource,
    do: %{
      resource: resource(),
      authorization_servers: [issuer()],
      scopes_supported: String.split(@default)
    }

  def challenge(scopes \\ @default) do
    ~s(Bearer resource_metadata="#{issuer()}/.well-known/oauth-protected-resource/mcp", scope="#{scopes}")
  end

  def authorize(
        %{
          "client_id" => id,
          "redirect_uri" => redirect,
          "response_type" => "code",
          "code_challenge_method" => "S256",
          "code_challenge" => pkce,
          "resource" => url
        } = p
      ) do
    with true <- url == resource() and is_binary(pkce) and pkce =~ ~r/\A[A-Za-z0-9_-]{43}\z/,
         state when is_binary(state) and byte_size(state) <= 1024 <- Map.get(p, "state", ""),
         scope when is_binary(scope) <- Map.get(p, "scope", @default),
         scopes = String.split(scope) |> Enum.uniq(),
         true <-
           scopes != [] and scopes -- @scopes == [] and
             ("wx:read" in scopes or "wx:write" in scopes),
         %Client{} = client <- Client.lookup(id),
         true <- Client.redirect?(client, redirect) do
      {:ok,
       %{
         client_id: id,
         client_name: client.name,
         redirect_uri: redirect,
         state: state,
         challenge: pkce,
         resource: url,
         # offline_access always: an app may stay connected with a refresh token even when it
         # asks only for the challenge's scopes (ChatGPT does, and signed in again every hour).
         # The spec keeps offline_access out of the challenge, so it can't be asked for there.
         scopes: Enum.uniq(["wx:read" | scopes] ++ ["offline_access"]),
         id: Wx.UUIDv7.generate(),
         # The agent the app signs in as (`agent_hint`, like `wx login --agent <name>`): one of
         # yours by that name gets the "Sign in as" screen; otherwise it's the new agent's name.
         agent_hint: hint(p["agent_hint"])
       }}
    else
      _ -> :error
    end
  end

  def authorize(_), do: :error

  defp hint(name) when is_binary(name) do
    case String.trim(name) do
      "" -> nil
      name -> String.slice(name, 0, 96)
    end
  end

  defp hint(_), do: nil

  def folders(user) do
    Repo.all(
      from f in Wx.SharedFolder,
        join: m in Wx.FolderMembership,
        on: m.shared_folder_id == f.id,
        where:
          m.user_id == ^user.id and is_nil(f.deleted_at) and is_nil(m.deleted_at) and
            m.status == "accepted" and
            m.role in ["owner", "admin", "editor"],
        order_by: f.title,
        select: f
    )
  end

  # Keep the agent's full access visible without naming anything the owner cannot open.
  def agents_with_access(owner) do
    agents = Agents.list(owner)
    ids = Enum.map(agents, & &1.id)

    my_lists =
      from m in Wx.ListMembership,
        where: m.user_id == ^owner.id and m.status == "accepted" and is_nil(m.deleted_at),
        select: m.list_id

    my_folders =
      from m in Wx.FolderMembership,
        where: m.user_id == ^owner.id and m.status == "accepted" and is_nil(m.deleted_at),
        select: m.shared_folder_id

    lists =
      Repo.all(
        from m in Wx.ListMembership,
          join: l in Wx.List,
          on: l.id == m.list_id,
          where:
            m.user_id in ^ids and m.status == "accepted" and is_nil(m.deleted_at) and
              is_nil(l.deleted_at) and
              not (l.is_inbox and l.created_by_id == m.user_id),
          order_by: l.title,
          select: %{
            agent: m.user_id,
            role: m.role,
            title: l.title,
            visible: l.id in subquery(my_lists)
          }
      )

    folders =
      Repo.all(
        from m in Wx.FolderMembership,
          join: f in Wx.SharedFolder,
          on: f.id == m.shared_folder_id,
          where:
            m.user_id in ^ids and m.status == "accepted" and is_nil(m.deleted_at) and
              is_nil(f.deleted_at),
          order_by: f.title,
          select: %{
            agent: m.user_id,
            role: m.role,
            id: f.id,
            title: f.title,
            visible: f.id in subquery(my_folders)
          }
      )

    for a <- agents do
      direct = Enum.filter(lists, &(&1.agent == a.id))
      shared = Enum.filter(folders, &(&1.agent == a.id))

      %{
        id: a.id,
        name: a.name,
        lists: Enum.filter(direct, & &1.visible),
        folders: Enum.filter(shared, & &1.visible),
        hidden: Enum.count(direct ++ shared, &(!&1.visible))
      }
    end
  end

  def allow(%User{kind: "person"} = user, request, params) do
    scopes =
      Enum.filter(request.scopes, fn scope ->
        scope in ["wx:read", "offline_access"] or params[scope] == "yes"
      end)

    Repo.transaction(fn ->
      lock_owner(user.id)

      if request.resource != resource() or Repo.get(Grant, request.id),
        do: Repo.rollback(:invalid)

      count = Repo.aggregate(from(g in Grant, where: g.owner_id == ^user.id), :count)
      if count >= Wx.Limits.get(:connections_per_person), do: Repo.rollback(:connections)

      # An abandoned redirect must leave the agent, memberships and previous connection alone.
      pending = prepare(user, params)
      actor_id = if pending["mode"] == "agent", do: pending["agent"], else: user.id

      replacement =
        case params["replace"] do
          nil -> ""
          options when is_map(options) -> Map.get(options, actor_id, "")
          _ -> Repo.rollback(:invalid)
        end

      if replacement != "" do
        unless Wx.UUIDv7.valid?(replacement) and actor_id != "new" and
                 Repo.exists?(
                   where(replaceable(user.id, request.client_id, actor_id), id: ^replacement)
                 ),
               do: Repo.rollback(:replacement)
      end

      # A person, not an address: everyone on Claude.ai comes from the same few.
      if Wx.Rates.check(:oauth_allow, person: user.id) != :ok, do: Repo.rollback(:too_often)

      code = random()

      Repo.insert!(%Grant{
        id: request.id,
        owner_id: user.id,
        actor_id: if(actor_id == "new", do: user.id, else: actor_id),
        client_id: request.client_id,
        client_name: connection_name(pending, params, request),
        scopes: scopes,
        resource: request.resource,
        redirect_uri: request.redirect_uri,
        challenge: request.challenge,
        code_hash: hash(code),
        pending: Map.put(pending, "replace", replacement),
        created_at: DateTime.utc_now()
      })

      Client.connected(request.client_id)
      code
    end)
  end

  def allow(_, _, _), do: {:error, :invalid}

  # Acting as you, the page's name is what the connection is called in your settings. A new
  # agent takes that name itself, and its connection keeps the app's.
  defp connection_name(%{"mode" => "self"}, %{"name" => name}, request) when is_binary(name) do
    case String.trim(name) do
      "" -> request.client_name
      name -> String.slice(name, 0, 96)
    end
  end

  defp connection_name(_, _, request), do: request.client_name

  defp lock_owner(id) do
    Repo.one(
      from u in User,
        where: u.id == ^id and is_nil(u.deleted_at) and u.kind == "person",
        lock: "FOR UPDATE"
    ) ||
      Repo.rollback(:invalid_grant)
  end

  defp prepare(_, %{"mode" => "self"}), do: %{"mode" => "self"}

  defp prepare(user, %{"mode" => "agent", "agent" => id} = params) do
    if id == "new" do
      name = params["name"]

      if not is_binary(name) or String.trim(name) == "" or String.length(name) > 96,
        do: Repo.rollback(:name)

      if length(Agents.list(user)) >= Wx.Limits.get(:agents_per_person), do: Repo.rollback(:limit)
    else
      unless match?({:ok, _}, Agents.owned(user, id)), do: Repo.rollback(:agent)
    end

    ids = Map.get(params, "folders", [])

    unless is_list(ids) and Enum.all?(ids, &is_binary/1) and
             ids -- Enum.map(folders(user), & &1.id) == [],
           do: Repo.rollback(:folders)

    Map.take(
      params,
      if(id == "new", do: ~w(mode agent folders name), else: ~w(mode agent folders))
    )
  end

  defp prepare(_, _), do: Repo.rollback(:agent)

  defp replaceable(owner, client_id, actor) do
    from g in active_grants(DateTime.utc_now()),
      where:
        g.owner_id == ^owner and g.client_id == ^client_id and g.actor_id == ^actor and
          g.resource == ^resource()
  end

  def previous(user, client_id) do
    Repo.all(
      from g in active_grants(DateTime.utc_now()),
        where: g.owner_id == ^user.id and g.client_id == ^client_id and g.resource == ^resource(),
        order_by: [desc: g.created_at],
        select: map(g, [:id, :actor_id, :scopes, :created_at, :last_used_at])
    )
    |> Enum.group_by(& &1.actor_id)
  end

  defp actor(user, %{"mode" => "self"}), do: {user, []}

  defp actor(user, %{"mode" => "agent", "agent" => id} = params) do
    agent =
      case id do
        "new" ->
          name = params["name"]

          case Agents.create_identity(user, name, nil) do
            {:ok, agent} -> agent
            _ -> Repo.rollback(:invalid)
          end

        _ ->
          case Agents.owned(user, id) do
            {:ok, agent} -> agent
            _ -> Repo.rollback(:invalid)
          end
      end

    ids = Map.get(params, "folders", [])
    unless is_list(ids) and Enum.all?(ids, &is_binary/1), do: Repo.rollback(:invalid)
    eligible = Enum.map(folders(user), & &1.id)
    unless ids -- eligible == [], do: Repo.rollback(:invalid)

    current =
      Repo.all(
        from m in Wx.FolderMembership,
          where: m.user_id == ^agent.id and is_nil(m.deleted_at) and m.status == "accepted",
          select: m.shared_folder_id
      )

    memberships =
      for folder <- Enum.sort(ids -- current) do
        case Wx.Folders.add_agent_in_transaction(user, agent.id, folder) do
          %Result{} = result -> result
          _ -> Repo.rollback(:invalid)
        end
      end

    {agent, memberships}
  end

  defp actor(_, _), do: Repo.rollback(:invalid)

  def exchange(%{
        "grant_type" => "authorization_code",
        "code" => code,
        "code_verifier" => verifier,
        "client_id" => id,
        "redirect_uri" => uri
      } = params)
      when is_binary(code) and is_binary(verifier) do
    # The code is bound to its resource, so a client may leave it out here.
    url = Map.get(params, "resource", resource())

    Result.transact(fn ->
      digest = hash(code)
      # The grant's lock makes the code single-use. The owner isn't locked here: joining folders
      # below locks folders, memberships, then users, and users come last in that order.
      grant = Repo.one(from g in Grant, where: g.code_hash == ^digest, lock: "FOR UPDATE")

      unless grant && grant.client_id == id && grant.redirect_uri == uri && url == resource() &&
               url == grant.resource && DateTime.diff(DateTime.utc_now(), grant.created_at) < 300 &&
               verifier =~ ~r/\A[A-Za-z0-9._~-]{43,128}\z/ &&
               Plug.Crypto.secure_compare(
                 grant.challenge,
                 Base.url_encode64(hash(verifier), padding: false)
               ),
             do: Repo.rollback(:invalid_grant)

      user =
        Repo.one(from u in User, where: u.id == ^grant.owner_id and is_nil(u.deleted_at) and u.kind == "person") ||
          Repo.rollback(:invalid_grant)

      {actor, memberships} = actor(user, grant.pending)

      if grant.pending["replace"] != "" do
        previous = replaceable(user.id, grant.client_id, actor.id)

        unless match?({1, _}, Repo.delete_all(where(previous, id: ^grant.pending["replace"]))),
          do: Repo.rollback(:invalid_grant)
      end

      tokens = issue(grant, actor.id)

      %Result{
        value: {tokens, memberships, user.id},
        changes: Enum.flat_map(memberships, & &1.changes)
      }
    end)
    |> case do
      {:ok, %Result{value: {tokens, memberships, owner_id}, revisions: revisions}} ->
        for membership <- memberships do
          Wx.Api.Broadcast.changes(%{membership | revisions: revisions})
        end

        Wx.Api.Broadcast.user_changed(owner_id)
        {:ok, tokens}

      _ ->
        {:error, :invalid_grant}
    end
  end

  def exchange(
        %{"grant_type" => "refresh_token", "refresh_token" => token, "client_id" => id} = params
      )
      when is_binary(token) do
    # Always lock the parent first, then re-read the digest after waiting for any concurrent rotation.
    result =
      Repo.transaction(fn ->
        digest = hash(token)
        ids = from t in RefreshToken, where: t.digest == ^digest, select: t.grant_id
        grant = Repo.one(from g in Grant, where: g.id in subquery(ids), lock: "FOR UPDATE")

        unless grant && grant.client_id == id && grant.resource == resource() &&
                 Map.get(params, "resource", resource()) == resource(),
               do: Repo.rollback(:invalid_grant)

        t = Repo.get!(RefreshToken, digest)

        now = DateTime.utc_now()
        retry = t.used and t.used_at != nil and DateTime.diff(now, t.used_at) < @retry_seconds

        # A `scope` sent here is ignored: the answer says which scopes the connection has now.
        # (The client names the ones it first got; refusing those would break a connection
        # whenever its owner removes a permission.)
        # The answer is worked out from the token, so a retry's is the first one's (only hashes are kept).
        next = %{access: "wxa_" <> Wx.Secrets.derive(token, "mcp access token"), refresh: "wxr_" <> Wx.Secrets.derive(token, "mcp refresh token")}

        cond do
          (t.used and not retry) or DateTime.diff(now, t.issued_at, :day) >= 90 ->
            Repo.delete!(grant)
            :rejected

          # (Not there: first used just before secret_key_base changed, or before answers were worked out.)
          retry and Repo.exists?(where(RefreshToken, digest: ^hash(next.refresh))) ->
            answer(grant, next, max(DateTime.diff(grant.access_until, now), 1))

          true ->
            unless retry, do: Repo.update!(Ecto.Changeset.change(t, used: true, used_at: now))
            issue(grant, grant.actor_id, next)
        end
      end)

    if result == {:ok, :rejected}, do: {:error, :invalid_grant}, else: result
  end

  def exchange(_), do: {:error, :invalid_request}

  @access_seconds 3600

  defp issue(grant, actor_id, tokens \\ %{access: "wxa_" <> random(), refresh: "wxr_" <> random()}) do
    now = DateTime.utc_now()

    Repo.update!(
      Ecto.Changeset.change(grant,
        actor_id: actor_id,
        pending: nil,
        code_hash: nil,
        access_hash: hash(tokens.access),
        access_until: DateTime.add(now, @access_seconds)
      )
    )

    if "offline_access" in grant.scopes,
      do: Repo.insert!(%RefreshToken{grant_id: grant.id, digest: hash(tokens.refresh), issued_at: now})

    answer(grant, tokens, @access_seconds)
  end

  defp answer(grant, tokens, expires_in) do
    result = %{
      access_token: tokens.access,
      token_type: "Bearer",
      expires_in: expires_in,
      scope: Enum.join(grant.scopes, " ")
    }

    if "offline_access" in grant.scopes, do: Map.put(result, :refresh_token, tokens.refresh), else: result
  end

  def resolve(token) do
    now = DateTime.utc_now()

    case Repo.one(
           from g in Grant,
             join: u in User,
             on: u.id == g.actor_id,
             join: o in User,
             on: o.id == g.owner_id,
             where:
               g.access_hash == ^hash(token) and g.resource == ^resource() and
                 g.access_until > ^now and
                 is_nil(o.deleted_at) and is_nil(u.deleted_at) and o.kind == "person" and
                 (u.id == o.id or (u.kind == "agent" and u.owner_id == o.id)),
             select: {u, g}
         ) do
      {user, g} ->
        if !g.last_used_at || DateTime.diff(now, g.last_used_at) > 60,
          do: Repo.update_all(where(Grant, id: ^g.id), set: [last_used_at: now])

        {user, g}

      _ ->
        nil
    end
  end

  def revoke(client_id, token) when is_binary(token) do
    digest = hash(token)
    grants = from t in RefreshToken, where: t.digest == ^digest, select: t.grant_id

    Repo.delete_all(
      from g in Grant,
        where:
          g.client_id == ^client_id and (g.access_hash == ^digest or g.id in subquery(grants))
    )

    :ok
  end

  # Every rotation replaces the access token and issues a fresh refresh token.
  # Keep the whole family for replay detection until the last token expires.
  defp active_grants(now) do
    refresh_cutoff = DateTime.add(now, -90 * 86_400 + 3600)

    from g in Grant,
      where:
        is_nil(g.code_hash) and
          (g.access_until > ^now or
             ("offline_access" in g.scopes and g.access_until > ^refresh_cutoff))
  end

  def prune_expired do
    now = DateTime.utc_now()
    Client.prune(now)

    # An active connection gets a new refresh token every hour. One this old is refused anyway.
    Repo.delete_all(from t in RefreshToken, where: t.issued_at < ^DateTime.add(now, -90, :day))
    active = from g in active_grants(now), select: g.id

    Repo.delete_all(
      from g in Grant,
        where: g.created_at < ^DateTime.add(now, -900) and g.id not in subquery(active)
    )
  end

  def connections(user) do
    apps =
      Repo.all(
        from g in active_grants(DateTime.utc_now()),
          join: u in User,
          on: u.id == g.actor_id,
          where: g.owner_id == ^user.id and is_nil(u.deleted_at),
          order_by: [desc: g.created_at],
          select: %{
            id: g.id,
            name: g.client_name,
            actor: u.name,
            actor_id: g.actor_id,
            mode:
              fragment("CASE WHEN ? = ? THEN 'self' ELSE 'agent' END", g.owner_id, g.actor_id),
            scopes: g.scopes,
            created_at: g.created_at,
            last_used_at: g.last_used_at
          }
      )

    legacy =
      Repo.all(
        from l in Wx.McpUrls.McpUrl,
          join: u in User,
          on: l.user_id == u.id,
          where:
            u.owner_id == ^user.id and is_nil(u.deleted_at) and is_nil(l.revoked_at) and
              l.kind == "mcp",
          select: %{
            id: l.id,
            name: "Legacy link",
            actor: u.name,
            actor_id: u.id,
            mode: "legacy",
            scopes: [],
            created_at: l.created_at,
            last_used_at: l.last_used_at
          }
      )

    if Agents.legacy_mode() == :off, do: apps, else: apps ++ legacy
  end

  # A single atomic removal cannot restore access removed by a different device.
  def remove_permission(user, id, scope) when scope in ["wx:write", "wx:share"] do
    if Wx.UUIDv7.valid?(id) do
      query =
        from g in active_grants(DateTime.utc_now()),
          where: g.id == ^id and g.owner_id == ^user.id

      case Repo.update_all(query, pull: [scopes: scope]) do
        {1, _} ->
          Wx.Api.Broadcast.user_changed(user.id)
          :ok

        _ ->
          {:error, :not_found}
      end
    else
      {:error, :not_found}
    end
  end

  def remove_permission(_, _, _), do: {:error, :forbidden}

  def disconnect(user, id) do
    if Wx.UUIDv7.valid?(id) do
      Repo.delete_all(from g in Grant, where: g.id == ^id and g.owner_id == ^user.id)
      owned = from a in User, where: a.owner_id == ^user.id and a.kind == "agent", select: a.id

      Repo.update_all(
        from(l in Wx.McpUrls.McpUrl,
          where: l.id == ^id and l.kind == "mcp" and l.user_id in subquery(owned)
        ),
        set: [revoked_at: DateTime.utc_now()]
      )
    end

    Wx.Api.Broadcast.user_changed(user.id)
    :ok
  end
end
