defmodule Wx.Api.Router do
  @moduledoc """
  One router for every door. The user channel and the HTTP controller both
  call `call/4`, so their behaviour can't drift.

  Returns `{:ok, body}` or `{:error, status, body}`. Successful writes also
  broadcast live updates to every affected user (after the transaction commits).

  Response shapes:
    * single object: `%{object: ...}`
    * many objects: `%{objects: [...]}`
    * revisions: `%{revisions: [%{id, revision}]}`
    * writes: `%{object: ..., changes: [...]}`
  """

  require Logger
  alias Wx.{Folders, Lists, Memberships, Tasks, User}
  alias Wx.Api.{Broadcast, Json}
  alias Wx.Sync.{Reads, Result}

  @doc """
  `call/4` for a request from outside (an app, the web, MCP, curl): first the rate
  limits (Wx.Rates), per person and per network (`Wx.Rates.client_ip/0`). Writes the
  server makes itself (imports, restoring a backup, a duplicate's copies) use
  `call/4` and aren't counted; neither is anything nested inside a request.
  """
  def request(method, path, params, %User{} = user) do
    if Process.get(:wx_in_request) do
      call(method, path, params, user)
    else
      Process.put(:wx_in_request, true)

      try do
        method = method |> to_string() |> String.upcase()
        segments = path |> to_string() |> String.split("/", trim: true) |> strip_version()

        case rate(method, segments, params || %{}) do
          {action, amount} ->
            case Wx.Rates.check(action, [person: user.id, network: Wx.Rates.client_ip()], amount: amount) do
              :ok -> call(method, path, params, user)
              {:error, reason} -> error(reason)
            end

          nil ->
            call(method, path, params, user)
        end
      after
        Process.delete(:wx_in_request)
      end
    end
  end

  # What a request counts against (docs/limits.md, "Rate limits").
  defp rate("POST", ["tasks"], _params), do: {:task, 1}
  defp rate("POST", ["comments"], _params), do: {:comment, 1}
  defp rate("POST", ["messages"], _params), do: {:message, 1}
  defp rate("POST", ["reports"], _params), do: {:report, 1}
  defp rate("POST", ["diagnostics"], _params), do: {:diagnostic, 1}
  # Adding your own agent invites nobody (it joins at once, and only your agents can be added).
  defp rate("POST", [path], %{"agent_id" => _}) when path in ["list_memberships", "folder_memberships"], do: nil
  defp rate("POST", [path], _params) when path in ["list_memberships", "folder_memberships"], do: {:invitation, 1}

  # Invite links: making one or changing its role, and joining by one (a wrong token counts too).
  defp rate("POST", ["invite_links", "join"], _params), do: {:invite_link_join, 1}
  defp rate("POST", ["invite_links"], _params), do: {:invite_link, 1}
  defp rate("PUT", ["invite_links", _id], _params), do: {:invite_link, 1}

  # Bytes, once per file: an app sends a create again until its upload finishes.
  defp rate("POST", ["mcp_attachment"], %{"data" => data}) when is_binary(data), do: {:upload_bytes,div(byte_size(data)*3,4)}
  defp rate("POST", ["mcp_attachment"], %{"byte_size" => size}) when is_integer(size) and size > 0, do: {:upload_bytes,size}
  # Only a whole number of bytes is a size (Wx.Files refuses anything else).
  defp rate("POST", ["files"], %{"id" => id, "byte_size" => size}) when is_integer(size) do
    if is_binary(id) and Wx.UUIDv7.valid?(id) and Wx.Repo.get(Wx.Attachment, id), do: nil, else: {:upload_bytes, size}
  end
  # A profile picture: its bytes count like a file's.
  defp rate("POST", ["users", _id, "avatar"], %{"byte_size" => size}) when is_integer(size), do: {:upload_bytes, size}
  defp rate("POST", ["tasks", _id, "restore"], _params), do: {:task, 1}
  # Goes through everything that was ever in the list.
  defp rate("POST", ["lists", _id, "restore"], _params), do: {:list_restore, 1}
  defp rate("POST", ["trash", _kind, _id, "restore"], _params), do: {:list_restore, 1}

  defp rate(_method, _segments, _params), do: nil

  def call(method, path, params, %User{} = user) do
    started = System.monotonic_time()
    resource = path |> to_string() |> String.split("/", trim: true) |> strip_version() |> List.first() || ""

    # Queries made from here on are this resource's (Wx.Metrics); nested calls keep the outer one.
    outer = Process.get(:wx_api_resource)
    if is_nil(outer), do: Process.put(:wx_api_resource, "#{method |> to_string() |> String.upcase()} #{resource}")

    try do
      result = call_route(method, path, params, user)
      status = case result do
        {:ok, _} -> 200
        {:error, status, _} -> status
      end

      measure(started, method, resource, status)
      result
    rescue
      e ->
        measure(started, method, resource, 500)
        reraise e, __STACKTRACE__
    after
      if is_nil(outer), do: Process.delete(:wx_api_resource)
    end
  end

  # Each request's time, by method, resource and status (Wx.Metrics).
  defp measure(started, method, resource, status) do
    :telemetry.execute([:wx, :api, :request], %{duration: System.monotonic_time() - started}, %{
      method: method |> to_string() |> String.upcase(),
      resource: resource,
      status: status
    })
  end

  defp call_route(method, path, params, %User{} = user) do
    method = method |> to_string() |> String.upcase()
    segments = path |> to_string() |> String.split("/", trim: true) |> strip_version()
    params = params || %{}
    # The acting user, for notifications after a successful write (see write/1).
    Process.put(:wx_actor, user)

    with :ok <- few_enough_ids(params), {:ok, body} <- route(method, segments, params, user) do
      {:ok, Json.mask_personal(body, user.id)}
    else
      {:error, status, body} -> {:error, status, Json.mask_personal(body, user.id)}
    end
  rescue
    # An id that isn't one, or a value of the wrong kind.
    e in [Ecto.Query.CastError, ArgumentError] ->
      Logger.info("#{method} #{path |> to_string() |> String.split("/", trim: true) |> List.first()}: refused (#{inspect(e.__struct__)})")
      {:error, 422, %{error: "invalid", message: "Something in that request isn't valid."}}
  end

  # The apps ask for 100 at a time (SyncEngine.batchSize, since the first build).
  @max_ids 1_000
  def max_ids, do: @max_ids

  defp few_enough_ids(%{"ids" => ids}) when is_binary(ids), do: few_enough_ids(%{"ids" => String.split(ids, ",", trim: true)})
  defp few_enough_ids(%{"ids" => ids}) when is_list(ids) and length(ids) > @max_ids, do: error({:invalid, "Ask for at most #{@max_ids} ids at a time."})
  defp few_enough_ids(_params), do: :ok

  defp strip_version(["v1" | rest]), do: rest
  defp strip_version(segments), do: segments

  # Reads

  # `personal`: a fingerprint of the user's own rows (Reads.personal/1); a client that holds the
  # same one skips fetching them on this walk.
  # `since`: the root revision the app holds. When it's the latest (Wx.RootRevisions), the
  # answer is `unchanged` without the database: a deploy is every app asking this at once.
  defp route("GET", ["root"], params, user) do
    since =
      case params["since"] do
        n when is_integer(n) -> n
        n when is_float(n) and n == trunc(n) -> trunc(n)
        _ -> nil
      end

    if is_integer(since) and since >= 0 and Wx.RootRevisions.get(user.root_id) == since do
      {:ok, %{object: %{type: "root", id: user.root_id, revision: since}, unchanged: true}}
    else
      {root, personal} = Reads.root_and_personal(user)
      {:ok, %{object: Json.encode(root), personal: personal}}
    end
  end

  defp route("GET", ["user"], _params, user), do: one(Reads.user(user))
  defp route("PUT", ["users", id], params, user), do: write(Wx.Accounts.update_profile(user, id, params))
  defp route("GET", ["export"], _params, user), do: {:ok, Wx.Export.for_user(user)}

  defp route("POST", ["users", id, "avatar"], params, user) do
    case Wx.Accounts.avatar_upload(user, id, params["content_type"], params["byte_size"]) do
      {:ok, body} -> {:ok, body}
      error -> write(error)
    end
  end

  defp route("GET", ["users", id, "avatar"], _params, user) do
    case Wx.Accounts.avatar_url(user, id) do
      {:ok, body} -> {:ok, body}
      error -> write(error)
    end
  end

  # Agents you own (account-level, not synced; the agents themselves sync as users).

  defp route("GET", ["connections"], _params, user),
    do: {:ok, %{url: Wx.MCP.OAuth.resource(), connections: Wx.MCP.OAuth.connections(user)}}

  defp route("PUT", ["connections", id], %{"remove" => scope}, user) do
    case Wx.MCP.OAuth.remove_permission(user, id, scope) do
      :ok -> {:ok, %{}}
      {:error, reason} -> error(reason)
    end
  end

  defp route("DELETE", ["connections", id], _params, user) do
    Wx.MCP.OAuth.disconnect(user, id)
    {:ok, %{}}
  end

  defp route("POST", ["mcp_attachment"], params, user) do
    case Wx.MCP.call("attach_file", params, user) do
      {:ok, result} -> {:ok, result}
      {:error, message} -> error({:invalid, message})
    end
  end

  # `server`: the address the app uses, for the prompt that signs `wx` in to it.
  # Each with where it works (`works_in`: its shared folders and lists you can open, and how many
  # more it's in that you can't), for Settings ▸ Agents on every client.
  defp route("GET", ["agents"], params, user) do
    places = Map.new(Wx.MCP.OAuth.agents_with_access(user), &{&1.id, &1})

    agents =
      for agent <- Wx.Agents.list(user) do
        p = places[agent.id] || %{folders: [], lists: [], hidden: 0}
        works_in = Enum.map(p.folders, &%{kind: "folder", id: &1.id, title: &1.title}) ++ Enum.map(p.lists, &%{kind: "list", title: &1.title})
        agent |> Wx.Agents.json(params["server"]) |> Map.merge(%{works_in: works_in, works_in_hidden: p.hidden})
      end

    {:ok, %{agents: agents}}
  end

  # Signs a computer out of an agent (its json's sign_ins).
  defp route("DELETE", ["agents", id, "sign_ins", sign_in], _params, user) do
    case Wx.Agents.sign_out(user, id, sign_in) do
      :ok -> {:ok, %{}}
      error -> write(error)
    end
  end

  # Makes an agent with the MCP URL and a one-time token for a runner.
  defp route("POST", ["agents"], params, user) do
    case Wx.Agents.create(user, params["name"], params["assistant"]) do
      {:ok, %{agent: agent, token: token, mcp_url: url}} -> {:ok, %{agent: Wx.Agents.json(agent), token: token, mcp_url: url}}
      error -> write(error)
    end
  end

  # Owner-only settings: pickup_from ("owner" or "anyone"), assistant. Its name is the user row's (PUT users/:id).
  defp route("PUT", ["agents", id], params, user) do
    case Wx.Agents.update(user, id, params) do
      {:ok, agent} -> {:ok, %{agent: Wx.Agents.json(agent)}}
      error -> write(error)
    end
  end

  # A new token, for scripts.
  defp route("POST", ["agents", id, "token"], params, user) do
    case Wx.Agents.token(user, id, params["server"]) do
      {:ok, body} -> {:ok, body}
      error -> write(error)
    end
  end

  # A new connector URL for the agent; the old one stops working.
  defp route("POST", ["agents", id, "mcp_url"], _params, user) do
    case Wx.Agents.mcp_url(user, id) do
      {:ok, created} -> {:ok, %{mcp_url: created}}
      error -> write(error)
    end
  end

  # An agent's work queue and claims: the agent itself ("me") or its owner.
  # Older apps call it "inbox". Chat messages are in a list of their own (`chat`): older `wx` expects a to-do in every `waiting` item.
  defp route("GET", ["agents", id, queue], _params, user) when queue in ["work_queue", "inbox"] do
    case Wx.Agents.self_or_owned(user, id) do
      {:ok, agent} -> {:ok, %{agent: Json.encode(agent), waiting: Enum.map(Wx.AgentWork.waiting_seen_by(user, agent), &Wx.AgentWork.json/1)} |> Map.merge(waiting_chat(user, agent))}
      error -> write(error)
    end
  end

  defp route("POST", ["agents", id, "claims"], %{"message_id" => message_id}, user) do
    with {:ok, agent} <- Wx.Agents.self_or_owned(user, id),
         {:ok, message} <- Wx.ChatWork.pick_up(user, agent, message_id) do
      {:ok, %{claim: %{message_id: message.id}, object: Json.encode(message)}}
    else
      {:error, reason} when reason in [:claimed, :not_waiting] -> not_claimed(reason)
      error -> write(error)
    end
  end

  defp route("POST", ["agents", id, "claims"], params, user) do
    with {:ok, agent} <- Wx.Agents.self_or_owned(user, id),
         {:ok, claim} <- Wx.AgentWork.claim(user, agent, params["task_id"], params["trigger"], params["runner"] || "api", params["session_url"]) do
      {:ok, %{claim: %{id: claim.id, task_id: claim.task_id, trigger: claim.trigger, runner: claim.runner, session_url: claim.session_url}}}
    else
      {:error, reason} when reason in [:claimed, :not_waiting] -> not_claimed(reason)
      error -> write(error)
    end
  end

  # An agent makes a list for someone it shares a list with (it becomes theirs; see Wx.Agents.make_list_for/3).
  defp route("POST", ["agents", "me", "lists"], params, %User{kind: "agent"} = agent) do
    case Wx.Agents.make_list_for(agent, params["for"], params["title"]) do
      {:ok, %{list: list, for: person, invited: invited}} -> {:ok, %{object: Json.encode(list), for: person.name, invited: invited}}
      {:error, message} when is_binary(message) -> {:error, 422, %{error: "invalid", message: message}}
    end
  end

  defp route("DELETE", ["agents", id], _params, user) do
    case Wx.Agents.delete(user, id) do
      :ok -> {:ok, %{deleted: true}}
      error -> write(error)
    end
  end

  # What else this server imports, by signing in on the web: the apps open /import/microsoft.
  defp route("GET", ["import"], _params, _user), do: {:ok, %{microsoft: Wx.Import.MicrosoftAPI.on?()}}
  defp route("POST", ["import", "wunderlist"], params, user), do: Wx.Import.Wunderlist.run(user, params)
  defp route("POST", ["import", source], params, user), do: Wx.Import.Sources.run(user, source, params)

  defp route("POST", ["mail_url"], _params, user), do: Wx.McpUrls.rotate_mail(user)

  # History: what happened to a to-do or list, and going back.
  defp route("GET", ["history"], %{"task_id" => id}, user), do: history(Wx.History.for_task(user, id))
  defp route("GET", ["history"], %{"list_id" => id}, user), do: history(Wx.History.for_list(user, id))

  defp route("POST", ["history", id, "restore"], _params, user) do
    case Wx.History.restore(user, id) do
      :ok -> {:ok, %{restored: true}}
      error -> write(error)
    end
  end

  defp route("POST", ["lists", id, "restore"], %{"at" => at}, user) do
    with {:ok, moment, _} <- DateTime.from_iso8601(at),
         :ok <- Wx.History.restore_list(user, id, moment) do
      {:ok, %{restored: true}}
    else
      {:error, :partial} -> {:error, 409, %{error: "partial", message: "Some things couldn't be restored (they changed meanwhile); try again."}}
      {:error, :invalid_format} -> {:error, 422, %{error: "invalid", message: "`at` must be a date and time."}}
      {:error, atom} when is_atom(atom) -> write({:error, atom})
    end
  end

  # The tip jar (docs/tip-jar.md): whether the apps show it, its tiers, and the Stripe links (`web`).
  # The App Store's apps pay through Apple; the Mac app from the website opens the links.
  defp route("GET", ["tip_jar"], _params, _user), do: {:ok, Wx.TipJar.config()}

  # Devices (signed-in apps and CLI profiles) and the security log.
  defp route("GET", ["devices"], _params, user) do
    this = Wx.Security.this_device_id()
    {:ok, %{devices: Enum.map(Wx.Security.devices(user), &Map.put(&1, :current, &1.id == this)), idle_days: Wx.Security.idle_days()}}
  end

  defp route("DELETE", ["devices", id], _params, user) do
    case Wx.Security.revoke_device(user, id) do
      :ok -> {:ok, %{revoked: true}}
      error -> write(error)
    end
  end

  defp route("GET", ["security_events"], _params, user) do
    {:ok, %{events: Enum.map(Wx.Security.events(user), &%{id: &1.id, kind: &1.kind, detail: &1.detail, text: Wx.Security.describe(&1), created_at: &1.created_at})}}
  end

  # The calendar feed: one secret URL per account; asking again replaces it.
  defp route("POST", ["calendar_feed"], _params, user), do: Wx.McpUrls.rotate_calendar(user)
  defp route("DELETE", ["calendar_feed"], _params, user), do: {:ok, %{deleted: Wx.McpUrls.revoke_calendar(user) == :ok}}

  # An agent signs in with the tokens its owner allows, and gets no other way in.
  defp route(method, ["users", id, what], _params, %{id: id, kind: "agent"})
       when method != "GET" and what in ~w(emails apple_link email_code email apple sign_in_code),
       do: {:error, 403, %{error: "forbidden"}}

  # More emails for an account, and linking an Apple ID (Wx.UserEmails).
  defp route("GET", ["users", id, "emails"], _params, %{id: id} = user),
    do: {:ok, %{emails: Wx.UserEmails.list(user), max: Wx.UserEmails.max(), apple: user.apple_sub != nil}}

  defp route("POST", ["users", id, "emails"], params, %{id: id} = user), do: plain(Wx.UserEmails.start(user, params["email"]))

  defp route("DELETE", ["users", id, "emails"], params, %{id: id} = user) do
    case Wx.UserEmails.remove(user, params["email"]) do
      {:ok, %Wx.Sync.Result{}} = result -> with({:ok, _} <- write(result), do: {:ok, %{removed: true}})
      other -> plain(other)
    end
  end

  defp route("POST", ["users", id, "apple_link"], params, %{id: id} = user), do: plain(Wx.UserEmails.link_apple(user, params["identity_token"], params["nonce_secret"], params["authorization_code"]))
  defp route("DELETE", ["users", id, "apple_link"], _params, %{id: id} = user), do: plain(Wx.UserEmails.unlink_apple(user))

  # A guest adding an email or Apple ID (Wx.Guests).
  defp route("POST", ["users", id, "email_code"], params, %{id: id} = user) do
    case Wx.Guests.start_email(user, params["email"]) do
      {:ok, %{sent: false}} -> {:ok, %{sent: false, message: Wx.SignIn.no_email_message()}}
      {:ok, %{code: code}} -> {:ok, Map.merge(%{sent: true}, if(Wx.SignIn.show_codes?(), do: %{dev_code: code}, else: %{}))}
      {:error, :rate_limited} -> {:error, 429, %{error: "rate_limited", message: "Too many codes; try again in an hour."}}
      error -> write(error)
    end
  end

  defp route("POST", ["users", id, "email"], params, %{id: id} = user) do
    case Wx.Guests.finish_email(user, params["email"], params["code"]) do
      {:error, {:wrong_code, left}} -> {:error, 422, %{error: "wrong_code", message: "That code isn't right (#{left} tries left)."}}
      {:error, :expired} -> {:error, 422, %{error: "expired", message: "That code has expired. Ask for a new one."}}
      other -> write(other)
    end
  end

  defp route("POST", ["users", id, "apple"], params, %{id: id} = user), do: write(Wx.Guests.add_apple(user, params["identity_token"], params["name"], params["nonce_secret"], params["authorization_code"]))

  # Deleting your account: first a code to your email, then DELETE with the code
  # (Wx.AccountDeletion). Development servers put the code in the reply, like sign-in.
  defp route("POST", ["users", id, "deletion_code"], _params, %{id: id} = user) do
    case Wx.AccountDeletion.start(user) do
      {:ok, %{code: code}} ->
        show = Wx.SignIn.show_codes?() or not Wx.Mailer.on?() or Wx.Guests.guest?(user)
        {:ok, Map.merge(%{sent: true, email: user.email}, if(show, do: %{dev_code: code}, else: %{}))}

      {:error, :rate_limited} ->
        {:error, 429, %{error: "rate_limited", message: "Too many codes; try again in an hour."}}

      error ->
        write(error)
    end
  end

  # To sign in on another device (Wx.SignIn.for_device/1): the apps' and the web's
  # Settings ▸ Account show the code, and the link as a QR code. 15 minutes, once (either
  # one uses up both), like an emailed code.
  defp route("POST", ["users", id, "sign_in_code"], _params, %{id: id} = user) do
    case with(:ok <- Wx.People.may_get_code(user), do: Wx.SignIn.for_device(user)) do
      {:ok, device} -> {:ok, Map.put(device, :email, user.email)}
      {:error, {:invalid, _}} = refused -> write(refused)
      {:error, :rate_limited} -> {:error, 429, %{error: "rate_limited", message: "Too many codes. Try again in an hour."}}
    end
  end

  defp route("DELETE", ["users", id], params, %{id: id} = user) do
    case Wx.AccountDeletion.finish(user, params["code"]) do
      :ok -> {:ok, %{deleted: true}}
      {:error, {:wrong_code, left}} -> {:error, 422, %{error: "wrong_code", message: "That code isn't right (#{left} tries left).", tries_left: left}}
      {:error, :expired} -> {:error, 422, %{error: "expired", message: "That code has expired. Ask for a new one."}}
      error -> write(error)
    end
  end

  # Children of a to-do that sync per list (Wx.ListItems). Files have their own
  # create and update (storage), defined before these.
  defp route("POST", ["files"], params, user), do: write(Wx.Files.create(user, params))
  defp route("PUT", ["files", id], params, user), do: write(Wx.Files.update(user, id, params))
  defp route("GET", ["files", id, "download"], _params, user), do: Wx.Files.download(user, id)

  for {path, type} <- [{"notes", :note}, {"comments", :comment}, {"files", :file}, {"subtasks", :subtask}, {"item_links", :item_link}, {"links", :link}, {"pages", :page}] do
    defp route("GET", [unquote(path), "revisions"], %{"list_id" => list_id}, user),
      do: {:ok, %{revisions: Wx.ListItems.revisions(user, unquote(type), list_id)}}

    defp route("GET", [unquote(path)], %{"task_id" => task_id}, user), do: many(Wx.ListItems.for_task(user, unquote(type), task_id))
    defp route("GET", [unquote(path)], params, user), do: many(Wx.ListItems.by_ids(user, unquote(type), ids(params), trash: trash?(params)))
    if type != :file do
      defp route("POST", [unquote(path)], params, user), do: write(Wx.ListItems.create(user, unquote(type), params))
      defp route("PUT", [unquote(path), id], params, user), do: write(Wx.ListItems.update(user, unquote(type), id, params))
    end

    defp route("DELETE", [unquote(path), id], params, user), do: write(Wx.ListItems.delete(user, unquote(type), id, params))
  end

  # A list's chat (Wx.Messages). Off, there are no such routes.
  defp route(method, ["messages" | rest] = segments, params, user) do
    if Wx.Messages.on?(), do: messages(method, rest, params, user), else: no_route(method, segments)
  end

  # Several settings at once, all or none (choosing a theme writes the theme and the font kept).
  defp route("PUT", ["settings"], %{"settings" => items}, user), do: write(Wx.UserItems.write_settings(user, items))

  # User-level items with the generic Wx.UserItems writes.
  for {path, type} <- [{"settings", :setting}, {"reminders", :reminder}, {"read_markers", :read_marker}] do
    defp route("GET", [unquote(path)], _params, user), do: many(Wx.UserItems.list(user, unquote(type)))
    defp route("POST", [unquote(path)], params, user), do: write(Wx.UserItems.create(user, unquote(type), params))
    defp route("PUT", [unquote(path), id], params, user), do: write(Wx.UserItems.update(user, unquote(type), id, params))
    defp route("DELETE", [unquote(path), id], params, user), do: write(Wx.UserItems.delete(user, unquote(type), id, params))
  end

  # Blocking people and reporting (docs/features.md, Report and block). Blocks are user-level rows,
  # synced with the rest of yours; a report is an email to the server's support address.
  defp route("GET", ["blocks"], _params, user), do: many(Wx.Blocks.list(user))
  defp route("POST", ["blocks"], params, user), do: write(Wx.Blocks.create(user, params))
  defp route("DELETE", ["blocks", id], params, user), do: write(Wx.Blocks.delete(user, id, params))

  defp route("POST", ["reports"], params, user) do
    case Wx.Reports.report(user, params) do
      {:ok, %{sent: sent, block: nil}} -> {:ok, %{reported: true, sent: sent, block: nil}}
      {:ok, %{sent: sent, block: result}} -> with({:ok, body} <- write({:ok, result}), do: {:ok, %{reported: true, sent: sent, block: body.object, changes: body.changes}})
      error -> write(error)
    end
  end

  # A diagnostic report from an app (Wx.Diagnostics, docs/diagnostics.md): emailed to support, answered with its code.
  defp route("POST", ["diagnostics"], params, user) do
    case Wx.Diagnostics.send(user, params) do
      {:ok, body} -> {:ok, body}
      {:error, status, body} -> {:error, status, body}
      {:error, reason} -> error(reason)
    end
  end

  defp route("GET", ["list_preferences"], _params, user), do: many(Wx.Preferences.for_user(user))
  defp route("POST", ["list_preferences"], params, user), do: write(Wx.Preferences.create(user, params))
  defp route("PUT", ["list_preferences", id], params, user), do: write(Wx.Preferences.update(user, id, params))
  defp route("DELETE", ["list_preferences", id], params, user), do: write(Wx.Preferences.delete(user, id, params))
  defp route("GET", ["users"], params, user), do: many(Reads.users_by_ids(user, ids(params)))

  defp route("GET", ["list_memberships"], %{"list_id" => list_id}, user),
    do: many(Reads.memberships_for_list(user, list_id))

  # By id: what a client asks for when it holds one at an unknown revision (it merges the one it asked for).
  defp route("GET", ["list_memberships"], %{"ids" => _} = params, user), do: many(Reads.memberships_by_ids(user, ids(params)))
  defp route("GET", ["list_memberships"], _params, user), do: many(Reads.memberships_for_user(user))

  defp route("GET", ["lists"], %{"shared_folder_id" => folder_id}, user), do: many(Reads.lists_in_folder(user, folder_id))
  defp route("GET", ["lists"], params, user), do: many(Reads.lists_by_ids(user, ids(params)))

  # A list's children for a walk, in one request (newer clients; older ones ask each kind's
  # /revisions and /list_memberships?list_id): every kind's ids and revisions, and the members.
  # `trash`: the app knows the Trash (Wx.Trash), so it's told what's in it too.
  defp route("GET", ["lists", id, "children"], params, user) do
    if Wx.UUIDv7.valid?(id) do
      {:ok, %{revisions: Wx.ListItems.list_revisions(user, id, trash: trash?(params)), members: Enum.map(Reads.memberships_for_list(user, id), &Json.encode/1)}}
    else
      {:ok, %{revisions: Wx.ListItems.list_revisions(user, :none), members: []}}
    end
  end

  defp route("GET", ["lists", id, "access_change"], params, user) do
    case Folders.access_change(user, id, Map.get(params, "shared_folder_id")) do
      {:ok, %{gains: gains, loses: loses}} ->
        {:ok, %{gains: Enum.map(gains, &Json.encode/1), loses: Enum.map(loses, &Json.encode/1)}}

      {:error, reason} ->
        error(reason)
    end
  end

  defp route("GET", ["private_folders"], _params, user), do: many(Reads.private_folders(user))
  defp route("GET", ["shared_folders"], params, user), do: many(Reads.shared_folders_by_ids(user, ids(params)))

  defp route("GET", ["folder_memberships"], %{"shared_folder_id" => folder_id}, user),
    do: many(Reads.memberships_for_folder(user, folder_id))

  defp route("GET", ["folder_memberships"], %{"ids" => _} = params, user), do: many(Reads.folder_memberships_by_ids(user, ids(params)))
  defp route("GET", ["folder_memberships"], _params, user), do: many(Reads.folder_memberships_for_user(user))

  defp route("GET", ["tasks", "revisions"], %{"list_id" => list_id}, user),
    do: {:ok, %{revisions: Reads.task_revisions(user, list_id)}}

  defp route("GET", ["tasks"], %{"list_id" => list_id}, user), do: many(Reads.tasks_for_list(user, list_id))
  defp route("GET", ["tasks"], params, user), do: many(Reads.tasks_by_ids(user, ids(params), trash: trash?(params)))

  # Writes

  defp route("POST", ["lists"], params, user), do: write(Lists.create(user, params))
  defp route("POST", ["lists", id, "duplicate"], params, user), do: Wx.Duplicate.list(user, id, params)
  defp route("PUT", ["lists", id], params, user), do: write(Lists.update(user, id, params))
  defp route("DELETE", ["lists", id], params, user), do: write(Lists.delete(user, id, params))

  defp route("POST", ["lists", id, "move"], params, user), do: write(Folders.move_list(user, id, params))

  defp route("POST", ["private_folders"], params, user), do: write(Folders.create_private(user, params))
  defp route("PUT", ["private_folders", id], params, user), do: write(Folders.update_private(user, id, params))
  defp route("DELETE", ["private_folders", id], params, user), do: write(Folders.delete_private(user, id, params))
  defp route("POST", ["private_folders", id, "share"], params, user), do: write(Folders.share_private(user, id, params))

  defp route("POST", ["shared_folders"], params, user), do: write(Folders.create_shared(user, params))
  defp route("PUT", ["shared_folders", id], params, user), do: write(Folders.update_shared(user, id, params))
  defp route("DELETE", ["shared_folders", id], params, user), do: write(Folders.delete_shared(user, id, params))

  defp route("POST", ["folder_memberships"], params, user), do: write(Folders.invite(user, params))
  defp route("PUT", ["folder_memberships", id], params, user), do: write(Folders.update_membership(user, id, params))
  defp route("DELETE", ["folder_memberships", id], params, user), do: write(Folders.delete_membership(user, id, params))

  defp route("POST", ["tasks"], params, user), do: write(Tasks.create(user, params))
  defp route("PUT", ["tasks", id], params, user), do: write(Tasks.update(user, id, params))
  # Several in one write: `{"tasks": [{"id": …, "revision": …, …}, …]}`, all of them or none.
  defp route("PUT", ["tasks"], %{"tasks" => changes}, user) when is_list(changes), do: write(Tasks.update_many(user, changes))
  defp route("DELETE", ["tasks", id], params, user), do: write(Tasks.delete(user, id, params))
  defp route("POST", ["tasks", id, "restore"], _params, user), do: write(Tasks.restore(user, id))

  # The Trash (Wx.Trash). `days`: how long things stay; nil when nothing is ever deleted for good.
  defp route("GET", ["trash"], _params, user), do: {:ok, %{days: Wx.Trash.days(), objects: Enum.map(Wx.Trash.lists(user), &%{&1 | deleted_at: DateTime.to_iso8601(&1.deleted_at)})}}
  defp route("POST", ["trash", "lists", id, "restore"], _params, user), do: write(Wx.Trash.restore_list(user, id))
  defp route("POST", ["trash", "shared_folders", id, "restore"], _params, user), do: write(Wx.Trash.restore_folder(user, id))
  defp route("DELETE", ["trash", "tasks", id], _params, user), do: write(Wx.Trash.delete_task(user, id))
  defp route("DELETE", ["trash", "lists", id], _params, user), do: write(Wx.Trash.delete_list(user, id))
  defp route("DELETE", ["trash", "shared_folders", id], _params, user), do: write(Wx.Trash.delete_folder(user, id))

  defp route("DELETE", ["trash"], _params, user) do
    {results, count} = Wx.Trash.empty(user)
    Enum.each(results, &Broadcast.changes/1)
    {:ok, %{deleted: count}}
  end

  # Invite links (online-only; owners manage them, anyone signed in joins).
  defp route("GET", ["invite_links"], params, user), do: link_reply(Wx.InviteLinks.get(user, params))
  defp route("GET", ["invite_links", "emailed"], params, user), do: (case Wx.InviteLinks.emailed(user, params) do
    {:ok, list} -> {:ok, %{emailed: list}}
    error -> link_reply(error)
  end)
  defp route("POST", ["invite_links"], params, user), do: link_reply(Wx.InviteLinks.create(user, params))
  defp route("PUT", ["invite_links", id], %{"role" => role}, user), do: link_reply(Wx.InviteLinks.update_role(user, id, role))
  defp route("DELETE", ["invite_links", id], _params, user), do: link_reply(with({:ok, _} <- Wx.InviteLinks.revoke(user, id), do: {:ok, nil}))
  defp route("POST", ["invite_links", "join"], %{"token" => token}, user), do: link_reply(Wx.InviteLinks.join(user, token), :joined)

  defp route("POST", ["list_memberships"], params, user), do: write(Memberships.invite(user, params))
  defp route("PUT", ["list_memberships", id], params, user), do: write(Memberships.update(user, id, params))
  defp route("DELETE", ["list_memberships", id], params, user), do: write(Memberships.delete(user, id, params))

  defp route(method, segments, _params, _user), do: no_route(method, segments)

  defp messages("GET", ["revisions"], %{"list_id" => list_id}, user), do: {:ok, %{revisions: Wx.Messages.revisions(user, list_id)}}
  defp messages("GET", [], params, user), do: many(Wx.Messages.by_ids(user, ids(params)))
  defp messages("POST", [], params, user), do: write(Wx.Messages.create(user, params))
  defp messages("PUT", [id], params, user), do: write(Wx.Messages.update(user, id, params))
  defp messages("DELETE", [id], params, user), do: write(Wx.Messages.delete(user, id, params))
  defp messages(method, rest, _params, _user), do: no_route(method, ["messages" | rest])

  defp waiting_chat(user, agent) do
    if Wx.Messages.on?(), do: %{chat: Enum.map(Wx.ChatWork.waiting_seen_by(user, agent), &Wx.ChatWork.json/1)}, else: %{}
  end

  defp not_claimed(:claimed), do: {:error, 409, %{error: "claimed", message: "Another runner has already started this."}}
  defp not_claimed(:not_waiting), do: {:error, 422, %{error: "not_waiting", message: "That isn't waiting for this agent."}}

  defp no_route(method, segments) do
    {:error, 404, %{error: "no_route", message: "#{method} /#{Enum.join(segments, "/")}"}}
  end

  defp one(row), do: {:ok, %{object: Json.encode(row)}}
  defp plain({:ok, value}), do: {:ok, value}
  defp plain({:error, reason}), do: error(reason)
  defp many(rows), do: {:ok, %{objects: Enum.map(rows, &Json.encode/1)}}

  defp link_reply(result, key \\ :link)
  defp link_reply({:ok, value}, :joined), do: {:ok, %{joined: value}}
  defp link_reply({:ok, value}, :link), do: {:ok, %{link: Wx.InviteLinks.json(value)}}
  defp link_reply({:error, :not_found}, _), do: {:error, 404, %{error: "not_found"}}
  defp link_reply({:error, :forbidden}, _), do: {:error, 403, %{error: "forbidden"}}
  defp link_reply({:error, {:invalid, message}}, _), do: {:error, 422, %{error: "invalid", message: message}}
  defp link_reply({:error, 409, body}, _), do: {:error, 409, body}
  defp link_reply({:error, status, body}, _) when is_integer(status), do: {:error, status, body}
  defp link_reply({:error, other}, _), do: {:error, 422, %{error: "invalid", message: inspect(other)}}

  defp write({:ok, %Result{} = result, extra}) do
    with {:ok, body} <- write({:ok, result}), do: {:ok, Map.merge(body, extra)}
  end

  defp write({:ok, %Result{value: %{shared_folder: folder, skipped: skipped}} = result}) do
    Broadcast.changes(result)
    notify(result)
    {:ok, %{object: Json.encode(folder), skipped: skipped, changes: Enum.map(result.changes, &Json.encode/1)}}
  end

  defp write({:ok, %Result{} = result}) do
    Broadcast.changes(result)
    notify(result)
    {:ok, %{object: Json.encode(result.value), changes: Enum.map(result.changes, &Json.encode/1)}}
  end

  # An invitation emailed to an address with no account (Wx.InviteLinks.or_email/4): no row to sync.
  defp write({:ok, {:emailed, email}}), do: {:ok, %{emailed: email}}
  defp write({:error, reason}), do: error(reason)

  defp notify(result) do
    case Process.get(:wx_actor) do
      %User{} = actor ->
        Wx.Notify.after_write(result, actor)

      _ ->
        :ok
    end
  end

  @doc false
  # For tests: the answer to a write's error.
  def error_reply(reason), do: error(reason)

  defp error(:not_found), do: {:error, 404, %{error: "not_found"}}
  defp error({:no_account, _}), do: error(:not_found)
  defp error(:forbidden), do: {:error, 403, %{error: "forbidden"}}
  defp error(:id_taken), do: {:error, 422, %{error: "id_taken"}}
  defp error(:already_member), do: {:error, 422, %{error: "already_member"}}
  defp error({:conflict, row}) do
    # A stale write, by the kind of row it was about (wx_conflicts_count in Wx.Metrics).
    :telemetry.execute([:wx, :api, :conflict], %{count: 1}, %{resource: Json.type_of(row)})
    {:error, 409, %{error: "conflict", current: Json.encode(row)}}
  end
  defp error({:invalid, %Ecto.Changeset{} = cs}), do: {:error, 422, %{error: "invalid", fields: errors(cs)}}
  defp error({:invalid, message}), do: {:error, 422, %{error: "invalid", message: message}}
  defp error({:rate_limited, action, retry_after}), do: {:error, 429, Wx.Rates.reply(action, retry_after)}
  # The database connection broke mid-write (a busy database): nothing was written; the app's
  # change stays pending and the next sync sends it again.
  defp error(:rollback), do: {:error, 503, %{error: "busy", message: "The server is busy. Your change will be sent again in a moment."}}

  defp error(:storage_not_running), do: {:error, 503, %{error: "storage_not_running", message: "Files can't be attached: storage isn't running. Start it with bin/storage start."}}

  # Any other reason: a 500 with a ref, recorded by its name only (the rest may hold what people wrote).
  defp error(reason) do
    name =
      case reason do
        atom when is_atom(atom) -> inspect(atom)
        tuple when is_tuple(tuple) and is_atom(elem(tuple, 0)) -> inspect(elem(tuple, 0))
        %{__struct__: struct} -> inspect(struct)
        _ -> "a value of another kind"
      end

    ref = Wx.Errors.record(:error, %RuntimeError{message: "the API has no answer for #{name}"}, [])
    {:error, 500, %{error: "server_error", ref: ref}}
  end

  defp errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {key, value}, acc -> String.replace(acc, "%{#{key}}", to_string(value)) end)
    end)
  end

  defp history({:ok, entries}), do: {:ok, %{history: entries}}
  defp history(error), do: write(error)

  defp trash?(params), do: params["trash"] in [true, "true"]

  defp ids(%{"ids" => ids}) when is_list(ids), do: Enum.filter(ids, &Wx.UUIDv7.valid?/1)
  defp ids(%{"ids" => ids}) when is_binary(ids), do: ids |> String.split(",", trim: true) |> ids_from_list()
  defp ids(_), do: []

  defp ids_from_list(list), do: ids(%{"ids" => list})
end
