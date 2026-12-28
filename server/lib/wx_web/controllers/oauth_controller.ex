defmodule WxWeb.OAuthController do
  use WxWeb, :controller
  alias Wx.MCP.{Client, OAuth}
  plug :private_response
  # An assistant's servers share a few addresses, so everyone's token requests come from the same ones.
  plug :limit, :oauth when action in [:register, :authorize]
  plug :limit, :oauth_token when action in [:token, :revoke]

  defp private_response(conn, _) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("content-security-policy", "frame-ancestors 'none'; base-uri 'none'")
  end

  defp limit(conn, action) do
    case Wx.Rates.check(action, network: WxWeb.ClientIP.from_conn(conn)) do
      :ok ->
        conn

      {:error, {:rate_limited, ^action, wait}} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(wait))
        |> put_status(429)
        |> json(%{error: "temporarily_unavailable"})
        |> halt()
    end
  end

  def metadata(conn, _), do: json(conn, OAuth.metadata())
  def protected(conn, _), do: json(conn, OAuth.protected_resource())

  def register(conn, _) do
    case Client.register(conn.body_params) do
      {:ok, result} -> conn |> put_status(201) |> json(result)
      _ -> error(conn, :invalid_client_metadata)
    end
  end

  def token(conn, _) do
    with {:ok, id} <- client(conn),
         {:ok, result} <- OAuth.exchange(Map.put(conn.body_params, "client_id", id)) do
      json(conn, result)
    else
      {:error, reason} -> error(conn, reason)
    end
  end

  def revoke(conn, _) do
    with {:ok, id} <- client(conn), token when is_binary(token) <- conn.body_params["token"] do
      OAuth.revoke(id, token)
      send_resp(conn, 200, "")
    else
      {:error, reason} -> error(conn, reason)
      _ -> error(conn, :invalid_request)
    end
  end

  defp client(conn) do
    p = conn.body_params

    credentials =
      case get_req_header(conn, "authorization") do
        [] ->
          {p["client_id"], if(p["client_secret"], do: "client_secret_post", else: "none"),
           p["client_secret"]}

        ["Basic " <> value] ->
          with {:ok, bytes} <- Base.decode64(value),
               [id, secret] <- String.split(bytes, ":", parts: 2),
               true <- is_nil(p["client_secret"]) and Map.get(p, "client_id", id) == id do
            {id, "client_secret_basic", secret}
          else
            _ -> nil
          end

        _ ->
          nil
      end

    with false <- Map.has_key?(p, "client_assertion") or Map.has_key?(p, "client_assertion_type"),
         {id, method, secret} <- credentials,
         true <- Client.authenticate(id, method, secret) do
      {:ok, id}
    else
      _ -> {:error, :invalid_client}
    end
  end

  defp error(conn, reason), do: conn |> put_status(400) |> json(%{error: reason})

  # Only an opaque, signed authorization request is carried through normal browser sign-in.
  def authorize(conn, p) do
    case OAuth.authorize(p) do
      {:ok, req} -> present(conn, req)
      _ -> error(conn, :invalid_request)
    end
  end

  def resume(conn, _) do
    with %{} = req <- WxWeb.Auth.pending_mcp_request(conn) do
      present(delete_session(conn, :mcp_request), req)
    else
      _ -> error(conn, :invalid_request)
    end
  end

  defp sign_in(conn, req) do
    token = Phoenix.Token.sign(conn, "mcp login", req)

    if byte_size(token) > 3100 do
      error(conn, :invalid_request)
    else
      conn |> delete_session(:connect_to) |> put_session(:mcp_request, token) |> redirect(to: "/sign_in")
    end
  end

  defp present(conn, req, retry_form \\ nil) do
    case conn.assigns.current_user do
      nil ->
        sign_in(conn, req)

      %Wx.User{kind: "person"} = user ->
        redirect = URI.parse(req.redirect_uri)
        agents = OAuth.agents_with_access(user)
        hint = Map.get(req, :agent_hint)
        # Signing in again as an agent you already have (the app named it) is its own screen, so
        # it's never unclear whether this makes something new.
        again = hint && Enum.find(agents, &(String.downcase(&1.name) == String.downcase(hint)))

        {problem, form} =
          retry_form ||
            {nil,
             %{
               "mode" => if(hint, do: "agent", else: "self"),
               "name" => hint || String.slice(req.client_name, 0, 96),
               "wx:write" => "yes"
             }}

        choices = %{
          mode: if(form["mode"] == "agent", do: "agent", else: "self"),
          name: if(is_binary(form["name"]), do: form["name"], else: ""),
          folders: if(is_list(form["folders"]), do: form["folders"], else: []),
          replace: if(is_map(form["replace"]), do: form["replace"], else: %{}),
          write: form["wx:write"] == "yes" and "wx:write" in req.scopes,
          share: form["wx:share"] == "yes" and "wx:share" in req.scopes
        }

        conn
        |> put_layout(false)
        |> put_view(html: WxWeb.OAuthHTML)
        |> render(if(again, do: :again, else: :consent),
          req: req,
          problem: problem,
          host: redirect.authority,
          client_host: URI.parse(req.client_id).authority,
          local: Client.loopback?(redirect.host),
          ticket: form["ticket"] || Phoenix.Token.sign(conn, "mcp consent", {user.id, req}),
          again: again,
          choices: choices,
          previous: OAuth.previous(user, req.client_id),
          folders: OAuth.folders(user)
        )

      _ ->
        error(conn, :access_denied)
    end
  end

  def consent(conn, _) do
    p = conn.body_params

    with %Wx.User{id: id} = user <- conn.assigns.current_user,
         token when is_binary(token) <- p["ticket"],
         {:ok, {^id, req}} <- Phoenix.Token.verify(conn, "mcp consent", token, max_age: 600) do
      case p["decision"] do
        "switch" ->
          Wx.Accounts.revoke_token(get_session(conn, :token))
          conn |> clear_session() |> configure_session(renew: true) |> sign_in(req)

        "cancel" ->
          finish(conn, req, %{error: "access_denied"})

        "allow" ->
          # "As an agent" always makes a new one, named by the page's one name field. An older
          # page (or client) may still send one of your agents' ids, checked to be yours.
          params = if p["mode"] == "agent" and p["agent"] in [nil, ""], do: Map.put(p, "agent", "new"), else: p

          case OAuth.allow(user, req, params) do
            {:ok, code} ->
              finish(conn, req, %{code: code})

            # Drawn again with what the person typed, not the rewritten params.
            {:error, reason} when reason in [:name, :agent, :folders, :replacement, :limit, :connections, :too_often] ->
              present(conn, req, {problem(reason), p})

            _ ->
              error(conn, :invalid_request)
          end

        _ ->
          error(conn, :invalid_request)
      end
    else
      _ -> error(conn, :invalid_request)
    end
  end

  defp problem(:name), do: "Give it a name of up to 96 characters."
  defp problem(:agent), do: "That agent isn't one of yours any more. Sign in again to make a new one."
  defp problem(:folders), do: "Folder access changed. Review the folders and try again."
  defp problem(:replacement), do: "That connection is no longer available. Review your selection."
  defp problem(:connections), do: "You have too many connected apps. Disconnect one in Settings ▸ Agents, then try again."
  defp problem(:too_often), do: "You've connected a lot of apps in the last hour. Try again in an hour."
  defp problem(:limit), do: "You've reached the agent limit. Delete one in Settings ▸ Agents, or sign in again as one you have."

  defp finish(conn, req, result) do
    params = Map.put(result, :iss, OAuth.issuer())
    params = if req.state == "", do: params, else: Map.put(params, :state, req.state)
    separator = if String.contains?(req.redirect_uri, "?"), do: "&", else: "?"
    redirect(conn, external: req.redirect_uri <> separator <> URI.encode_query(params))
  end
end
