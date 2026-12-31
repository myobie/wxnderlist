defmodule Wx.Import.MicrosoftAPI do
  @moduledoc """
  Signing in with Microsoft and reading Microsoft To Do (read-only, `Tasks.Read`).

  The sign-in is OAuth's authorization code with PKCE. We ask for no refresh token, so what we
  get works for about an hour, and it's only ever held in memory (`Wx.Import.MicrosoftRun`).

  Off unless configured (config/runtime.exs reads `MICROSOFT_CLIENT_ID` and
  `MICROSOFT_CLIENT_SECRET`):

      config :wxnderlist, :microsoft, client_id: "…", client_secret: "…", req_options: []
  """

  @sign_in "https://login.microsoftonline.com/common/oauth2/v2.0"
  @graph "https://graph.microsoft.com/v1.0"
  @scope "https://graph.microsoft.com/Tasks.Read"
  # Pages of a list we read at most: a hundred to-dos each, over what a list here holds.
  @max_pages 300

  def on?, do: config()[:client_id] not in [nil, ""] and config()[:client_secret] not in [nil, ""]
  defp config, do: Application.get_env(:wxnderlist, :microsoft, [])

  @doc "Where the browser goes to sign in. `verifier` is the secret half of PKCE."
  def sign_in_url(redirect_uri, state, verifier) do
    challenge = :crypto.hash(:sha256, verifier) |> Base.url_encode64(padding: false)

    @sign_in <>
      "/authorize?" <>
      URI.encode_query(client_id: config()[:client_id], response_type: "code", response_mode: "query", redirect_uri: redirect_uri, scope: @scope,
        state: state, code_challenge: challenge, code_challenge_method: "S256", prompt: "select_account")
  end

  @doc "Trades the code Microsoft sent back for access: `{:ok, token}`."
  def token(code, redirect_uri, verifier) do
    form = [client_id: config()[:client_id], client_secret: config()[:client_secret], grant_type: "authorization_code", code: code,
            redirect_uri: redirect_uri, code_verifier: verifier, scope: @scope]

    case Req.post(@sign_in <> "/token", [form: form, retry: false, receive_timeout: 15_000] ++ options()) do
      {:ok, %{status: 200, body: %{"access_token" => token}}} when is_binary(token) -> {:ok, token}
      _ -> {:error, :sign_in}
    end
  end

  @doc "Every list: `{:ok, lists}`."
  def lists(token), do: pages(token, @graph <> "/me/todo/lists")

  @doc "Every to-do in a list, each with its steps and linked items."
  def tasks(token, list_id) do
    base = "#{@graph}/me/todo/lists/#{escape(list_id)}/tasks"

    # Their documentation doesn't promise that steps come with the to-dos when asked: when they
    # don't, or it refuses, each to-do's are read on their own.
    result =
      case pages(token, base <> "?$top=100&$expand=checklistItems,linkedResources") do
        {:error, {:status, 400}} -> pages(token, base)
        other -> other
      end

    with {:ok, tasks} <- result, do: each(tasks, &with_parts(token, base, &1))
  end

  # A to-do with its steps and linked items: those that didn't come with it, or not all, are read.
  defp with_parts(token, base, task) do
    Enum.reduce_while(~w(checklistItems linkedResources), {:ok, task}, fn key, {:ok, task} ->
      if is_list(task[key]) and task[key <> "@odata.nextLink"] == nil do
        {:cont, {:ok, task}}
      else
        case pages(token, "#{base}/#{escape(task["id"])}/#{key}") do
          {:ok, items} -> {:cont, {:ok, Map.put(task, key, items)}}
          # Deleted there meanwhile.
          {:error, {:status, 404}} -> {:cont, {:ok, Map.put(task, key, [])}}
          error -> {:halt, error}
        end
      end
    end)
  end

  @doc "A to-do's files, by name and size (not their bytes)."
  def files(token, list_id, task_id), do: pages(token, files_url(list_id, task_id))

  @doc "Puts a file's bytes at `path`; one bigger than `max` stops coming in: `{:error, :too_big}`."
  def file_to(token, list_id, task_id, file_id, path, max \\ Wx.Limits.get(:file_bytes)) do
    into = fn {:data, bytes}, {request, response} ->
      # (Another try starts again, with a new response.)
      so_far = Req.Response.get_private(response, :so_far, 0)
      size = so_far + byte_size(bytes)

      if size > max do
        {:halt, {request, Req.Response.put_private(response, :so_far, size)}}
      else
        File.write!(path, bytes, if(so_far == 0, do: [], else: [:append]))
        {:cont, {request, Req.Response.put_private(response, :so_far, size)}}
      end
    end

    File.write!(path, "")
    url = "#{files_url(list_id, task_id)}/#{escape(file_id)}/$value"

    case get(token, url, into: into, receive_timeout: 60_000, whole: true) do
      {:ok, response} -> if Req.Response.get_private(response, :so_far, 0) > max, do: {:error, :too_big}, else: :ok
      error -> error
    end
  end

  defp files_url(list_id, task_id), do: "#{@graph}/me/todo/lists/#{escape(list_id)}/tasks/#{escape(task_id)}/attachments"
  defp escape(id), do: URI.encode(to_string(id), &URI.char_unreserved?/1)

  # Three at a time: Microsoft answers four at once for one person. In order; the first error ends it.
  defp each(items, fun) do
    items
    |> Task.async_stream(fun, max_concurrency: 3, timeout: :infinity)
    |> Enum.reduce_while({:ok, []}, fn
      {:ok, {:ok, item}}, {:ok, done} -> {:cont, {:ok, [item | done]}}
      {:ok, error}, _ -> {:halt, error}
    end)
    |> then(&with {:ok, done} <- &1, do: {:ok, Enum.reverse(done)})
  end

  # Every page of an answer. The next page's address comes from Microsoft: followed only at
  # Microsoft, as our access goes with it.
  defp pages(token, url, before \\ [], left \\ @max_pages)
  defp pages(_token, _url, _before, 0), do: {:error, :too_many}

  defp pages(token, url, before, left) do
    case get(token, url) do
      {:ok, %{"value" => items} = body} when is_list(items) ->
        case body["@odata.nextLink"] do
          nil -> {:ok, Enum.concat(Enum.reverse([items | before]))}
          @graph <> "/" <> _ = next -> pages(token, next, [items | before], left - 1)
          _ -> {:error, :unexpected}
        end

      {:ok, _} ->
        {:error, :unexpected}

      error ->
        error
    end
  end

  # Req waits as long as Microsoft says (Retry-After) when we're asked to slow down, and tries again.
  # `whole: true`: the response, not only its body.
  defp get(token, url, opts \\ []) do
    {whole, opts} = Keyword.pop(opts, :whole, false)
    options = [auth: {:bearer, token}, headers: [prefer: ~s(outlook.timezone="UTC")], retry: :transient, max_retries: 5, retry_log_level: false, receive_timeout: 30_000]

    case Req.get(url, options |> Keyword.merge(opts) |> Keyword.merge(options())) do
      {:ok, %{status: 200} = response} -> {:ok, if(whole, do: response, else: response.body)}
      {:ok, %{status: 401}} -> {:error, :signed_out}
      {:ok, %{status: status}} -> {:error, {:status, status}}
      {:error, _} -> {:error, :unreachable}
    end
  end

  defp options, do: config()[:req_options] || []
end
