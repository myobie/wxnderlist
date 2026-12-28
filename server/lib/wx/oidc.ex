defmodule Wx.OIDC do
  @moduledoc """
  Signing in with your own OIDC provider (Pocket ID, Authelia, Authentik, Keycloak…), on a
  self-hosted server only (`Wx.SelfHosted`). Off unless `OIDC_ISSUER`, `OIDC_CLIENT_ID` and
  `OIDC_CLIENT_SECRET` are set (docs/self-hosting.md, "Signing in with OIDC").

  The browser part is `WxWeb.OIDCController`. The `oidcc` library reads the provider's
  addresses and keys, keeps them fresh, and checks its tokens (signature, issuer, audience,
  expiry, nonce).

  Whose account it is (`sign_in/2`):

  1. The one linked to this provider's id for the person (`oidc_issuer` and `oidc_sub`).
  2. Else the one with their email, which is then linked. Only an email the provider says is
     verified (or any, with `OIDC_TRUST_EMAIL`), and never an admin's account: whoever runs the provider could otherwise become
     an admin by setting an email. An admin links theirs in Settings (`link/2`).
  3. Else a new one, only for someone in `OIDC_ALLOWED_GROUP`. Without that, an admin adds people.
  """

  import Ecto.Query
  alias Wx.{Accounts, Repo, SelfHosted, Security, User}

  @worker __MODULE__.Provider
  @flow_seconds 600
  # Asking the provider for something: ten seconds, not the library's minute.
  @request %{request_opts: %{timeout: 10_000}}
  # How we prove we're the client: the secret as it is. A provider can list signed ways too, which
  # the library would choose first, and refuse them for a client that's set up with a secret (Okta).
  @prove %{preferred_auth_methods: [:client_secret_basic, :client_secret_post]}

  # ── Settings ─────────────────────────────────────────────────────────────

  def on?, do: config() != nil

  defp config, do: if(SelfHosted.on?(), do: Application.get_env(:wxnderlist, :oidc))

  @doc "What the button and messages call the provider."
  def name, do: config()[:name] || "OIDC"

  @doc "Whether it's the only way to sign in (`OIDC_ONLY`): no email codes. Sign-in links and Add a Device still work."
  def only?, do: on?() and config()[:only] == true

  @doc "Whether the sign-in page has no email form: the provider is there, and no codes are emailed (`OIDC_ONLY`, or no email set up)."
  def instead_of_email?, do: on?() and not Wx.SignIn.email_codes?()

  @doc "Reads the settings as the server starts (`Wx.Application`). Tests set their own."
  def configure do
    if SelfHosted.on?() and is_nil(Application.get_env(:wxnderlist, :oidc)), do: Application.put_env(:wxnderlist, :oidc, from_env(System.get_env()))
    :ok
  end

  @doc """
  The settings from the environment: nil without an issuer. Raises, so the
  server says what's wrong when it starts, when one is missing or the address isn't https
  (except on this machine).
  """
  def from_env(env) do
    get = fn key -> env |> Map.get(key, "") |> String.trim() |> then(&if(&1 != "", do: &1)) end

    if issuer = get.("OIDC_ISSUER") do
      unless secure?(issuer), do: raise("OIDC_ISSUER has to start with https://")
      need = fn key -> get.(key) || raise("OIDC_ISSUER is set, so #{key} has to be too") end

      [
        issuer: issuer,
        client_id: need.("OIDC_CLIENT_ID"),
        client_secret: need.("OIDC_CLIENT_SECRET"),
        name: get.("OIDC_NAME") || "OIDC",
        group: get.("OIDC_ALLOWED_GROUP"),
        groups_claim: get.("OIDC_GROUPS_CLAIM") || "groups",
        only: get.("OIDC_ONLY") == "on",
        trust_email: get.("OIDC_TRUST_EMAIL") == "on"
      ]
    end
  end

  defp secure?(issuer) do
    case URI.parse(issuer) do
      %URI{scheme: "https", host: host} when host not in [nil, ""] -> true
      _ -> local?(issuer)
    end
  end

  defp local?(issuer), do: match?(%URI{scheme: "http", host: host} when host in ["localhost", "127.0.0.1"], URI.parse(issuer))

  @doc """
  What keeps the provider's addresses and keys, for the supervisor: nothing when it's off. A
  provider that doesn't answer is asked again, up to a minute apart, and never stops the server.
  """
  def children do
    case config() do
      nil ->
        []

      config ->
        [
          {Oidcc.ProviderConfiguration.Worker,
           %{
             issuer: config[:issuer],
             name: @worker,
             backoff_type: :random_exponential,
             backoff_max: 60_000,
             provider_configuration_opts: Map.put(@request, :quirks, %{allow_unsafe_http: local?(config[:issuer])})
           }}
        ]
    end
  end

  @doc "Whether the provider has told us its addresses and keys."
  def working?, do: match?({:ok, _}, provider())

  defp provider do
    with true <- is_pid(GenServer.whereis(@worker)) || {:error, :provider_not_ready},
         do: Oidcc.ClientContext.from_configuration_worker(@worker, config()[:client_id], config()[:client_secret])
  end

  # ── With the provider ────────────────────────────────────────────────────

  @doc """
  Where to send the browser, and what to keep in its session until it's back (`finish/3`).
  `{:error, :unreachable}` when the provider hasn't answered yet.
  """
  def start(redirect_uri) do
    flow = %{"state" => random(), "nonce" => random(), "verifier" => random(), "at" => System.system_time(:second)}

    with {:ok, context} <- provider(),
         {:ok, url} <-
           Oidcc.Authorization.create_redirect_url(
             context,
             @request
             |> Map.merge(@prove)
             |> Map.merge(%{
               redirect_uri: redirect_uri,
               state: flow["state"],
               nonce: flow["nonce"],
               pkce_verifier: flow["verifier"],
               scopes: scopes(context.provider_configuration.scopes_supported)
             })
           ) do
      {:ok, IO.iodata_to_binary(url), flow}
    else
      error -> unreachable(error)
    end
  end

  # Providers that have a scope for groups only send them when it's asked for; others refuse one they don't know.
  defp scopes(supported) do
    usual = ["openid", "profile", "email"]
    usual ++ for(scope <- Enum.uniq(["groups", groups_claim()]) -- usual, is_list(supported) and scope in supported, do: scope)
  end

  # What the provider calls someone's groups (`OIDC_GROUPS_CLAIM`): the exact name, dots and all.
  defp groups_claim, do: config()[:groups_claim] || "groups"

  @doc """
  The browser is back: who the provider says it is, `{:ok, %{sub, email, name, groups}}`. `email`
  is nil unless it's verified or `OIDC_TRUST_EMAIL` is on (then `unverified` has it). Errors: `:expired` (not a sign-in this
  browser started, or too long ago), `:cancelled`, `:unreachable`, `:invalid`.
  """
  def finish(params, flow, redirect_uri) do
    with :ok <- ours(params, flow),
         :ok <- answered(params),
         {:ok, context} <- ready(provider()),
         {:ok, token} <-
           Oidcc.Token.retrieve(
             params["code"],
             context,
             @request |> Map.merge(@prove) |> Map.merge(%{redirect_uri: redirect_uri, nonce: flow["nonce"], pkce_verifier: flow["verifier"], trusted_audiences: [], refresh_jwks: refresh_keys()})
           ),
         %{"sub" => sub} = claims when is_binary(sub) and sub != "" <- token.id.claims,
         {:ok, claims} <- more(claims, token, context) do
      {:ok, identity(claims)}
    else
      {:error, reason} when reason in [:expired, :cancelled, :invalid] -> {:error, reason}
      error -> unreachable(error)
    end
  end

  defp ours(%{"state" => state}, %{"state" => ours, "at" => at}) when is_binary(state) do
    if Plug.Crypto.secure_compare(state, ours) and System.system_time(:second) - at in 0..@flow_seconds, do: :ok, else: {:error, :expired}
  end

  defp ours(_params, _flow), do: {:error, :expired}

  # A provider can say who it is (RFC 9207): then it has to be ours.
  defp answered(%{"iss" => iss} = params) do
    if iss == config()[:issuer], do: answered(Map.delete(params, "iss")), else: {:error, :invalid}
  end

  defp answered(%{"error" => "access_denied"}), do: {:error, :cancelled}
  defp answered(%{"code" => code}) when is_binary(code) and code != "", do: :ok
  defp answered(_params), do: {:error, :invalid}

  defp ready({:ok, context}), do: {:ok, context}
  defp ready(_), do: {:error, :provider_not_ready}

  defp refresh_keys, do: :oidcc_jwt_util.refresh_jwks_fun(@worker)

  # Some providers put only the id in the token, or some of the rest, and all of it where you ask for it.
  defp more(claims, token, context) do
    if Enum.all?(["email", "email_verified", groups_claim()], &Map.has_key?(claims, &1)) do
      {:ok, claims}
    else
      case context.provider_configuration.userinfo_endpoint do
        endpoint when is_binary(endpoint) ->
          with {:ok, info} <- Oidcc.Userinfo.retrieve(token, context, Map.put(@request, :refresh_jwks, refresh_keys())), do: {:ok, Map.merge(info, claims)}

        _ ->
          {:ok, claims}
      end
    end
  end

  defp identity(claims) do
    email = if is_binary(claims["email"]) and Wx.SignIn.address?(Wx.SignIn.normalize(claims["email"])), do: Wx.SignIn.normalize(claims["email"])
    verified? = claims["email_verified"] in [true, "true"] or config()[:trust_email] == true

    %{
      sub: claims["sub"],
      email: if(verified?, do: email),
      unverified: if(not verified?, do: email),
      name: text(claims["name"]) || text(claims["preferred_username"]),
      groups: claims[groups_claim()] |> List.wrap() |> Enum.filter(&is_binary/1)
    }
  end

  defp text(value) when is_binary(value), do: value |> String.trim() |> String.slice(0, Wx.Limits.get(:name_length)) |> then(&if(&1 != "", do: &1))
  defp text(_), do: nil

  # The library's reasons can hold what was in a token, so only their kind is logged.
  defp unreachable(error) do
    require Logger
    kind = case error do
      {:error, {:http_error, status, _}} -> "answered #{status}"
      {:error, reason} when is_atom(reason) -> to_string(reason)
      {:error, reason} when is_tuple(reason) -> inspect(elem(reason, 0))
      _ -> "gave an answer that isn't right"
    end
    Logger.warning("Signing in with OIDC didn't work: #{kind}")

    case error do
      {:error, {:http_error, status, _}} when status < 500 -> {:error, :invalid}
      {:error, reason} when reason in [:provider_not_ready, :timeout] -> {:error, :unreachable}
      {:error, {:http_error, _, _}} -> {:error, :unreachable}
      {:error, {:failed_connect, _}} -> {:error, :unreachable}
      _ -> {:error, :invalid}
    end
  end

  defp random, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  # ── Whose account it is ──────────────────────────────────────────────────

  @doc """
  Signs in who `finish/3` said it is. Answers as an email sign-in does, or `{:error, reason}`:
  `:admin` (an admin's email, not linked), `:other` (the account is linked to someone else at the
  provider), `:unverified`, `:closed` (nobody here, and no group is let in), `:not_in_group`.
  """
  def sign_in(%{sub: sub} = who, device) do
    case linked(sub) || by_email(who) do
      %User{} = user -> signed_in(user, device, newcomer(user))
      {:link, user} -> with(:ok <- put_link(user, sub), do: signed_in(user, device, newcomer(user)))
      {:error, _} = error -> error
      nil -> create(who, device)
    end
  end

  # Added by an admin, and here for the first time: as with any other way to sign in.
  defp newcomer(user) do
    case Security.first_sign_in(user) do
      %{"guessed" => guessed} -> {true, guessed}
      nil -> {false, false}
    end
  end

  defp signed_in(user, device, {new?, guessed?}) do
    Security.signed_in(user, device, name(), new?)
    {:ok, %{user: user, token: Accounts.issue_token(user, device), new_user: new?, new_account: guessed?}}
  end

  defp linked(sub), do: Repo.one(from u in User, where: u.oidc_issuer == ^config()[:issuer] and u.oidc_sub == ^sub and is_nil(u.deleted_at) and u.kind == "person")

  # The same whether or not the address has an account here: anyone at the provider could ask.
  defp by_email(%{email: nil, unverified: email}), do: if(email, do: {:error, :unverified})

  defp by_email(%{email: email}) do
    case Accounts.get_user_by_email(email) do
      nil -> nil
      %User{kind: kind} when kind != "person" -> {:error, :closed}
      %User{} = user ->
        cond do
          Wx.People.admin?(user) -> {:error, :admin}
          # The provider gave the address to someone new: it isn't the same person.
          user.oidc_sub != nil and user.oidc_issuer == config()[:issuer] -> {:error, :other}
          true -> {:link, user}
        end
    end
  end

  defp create(who, device) do
    group = config()[:group]

    cond do
      is_nil(group) -> {:error, :closed}
      group not in who.groups -> {:error, :not_in_group}
      is_nil(who.email) -> {:error, :unverified}
      true ->
        with {:ok, user} <- Wx.People.add_from_provider(who.email, who.name || Wx.SignIn.guess_name(who.email), name()),
             :ok <- put_link(user, who.sub),
             do: signed_in(user, device, {true, is_nil(who.name)})
    end
  end

  # Linked in the log; the email about the new sign-in says it was with the provider.
  defp put_link(user, sub) do
    Repo.update_all(where(User, id: ^user.id), set: [oidc_issuer: config()[:issuer], oidc_sub: sub])
    Security.record(user, :oidc_linked, name: name())
  end

  @doc "Links the provider's id to the account of someone signed in on the web, who asked for it in Settings."
  def link(%User{} = user, %{sub: sub}) do
    case linked(sub) do
      %User{id: id} when id == user.id ->
        :ok

      %User{} ->
        {:error, "That #{name()} account already signs in someone else here."}

      nil ->
        Repo.update_all(where(User, id: ^user.id), set: [oidc_issuer: config()[:issuer], oidc_sub: sub])
        Security.ways_in_changed(user, :oidc_linked, [name: name()], [user.email])
    end
  end

  @doc "Whether this account is linked to the provider this server uses."
  def linked?(%User{} = user), do: on?() and user.oidc_sub != nil and user.oidc_issuer == config()[:issuer]

  @doc "Unlinks it. Refused when it's the only way in."
  def unlink(%User{} = user) do
    if Wx.SignIn.email_codes?() do
      Repo.update_all(where(User, id: ^user.id), set: [oidc_issuer: nil, oidc_sub: nil])
      Security.ways_in_changed(user, :oidc_unlinked, [name: name()], [user.email])
    else
      {:error, "This server doesn't email codes, so #{name()} is your only way to sign in."}
    end
  end

  # ── Words ────────────────────────────────────────────────────────────────

  @doc "What someone is told when it doesn't work (nil: nothing, they stopped it themselves)."
  def message(:cancelled), do: nil
  def message(:closed), do: SelfHosted.ask()
  def message(:not_in_group), do: "#{name()} knows you, but you aren't in the group that can use this server. Ask whoever runs it to add you to the group."
  def message(:expired), do: "That took too long, or started in another browser. Try again."
  def message(:unreachable), do: "#{name()} isn't answering. Try again in a minute."
  def message(:unverified), do: "#{name()} hasn't checked your email address. Ask whoever runs it to mark it as verified."
  def message(:admin), do: "You're an admin of this server. Sign in another way first, then link #{name()} in Settings ▸ Account."
  def message(:other), do: "Your email is on an account that's linked to someone else at #{name()}. Ask whoever runs this server."
  def message(_), do: "Signing in with #{name()} didn't work. Try again."

  # ── Your other devices ───────────────────────────────────────────────────

  @doc """
  Whether the web shows "Sign in on your phone or computer": for someone who signs in with the
  provider (the apps can't, so they use Add a Device), until they close it or use a device of
  their own that isn't a browser.
  """
  def device_card?(%User{} = user) do
    linked?(user) and not user.device_card_closed and
      Enum.all?(Security.devices(user), &(Security.kind(&1.name) == :web))
  end

  def close_device_card(%User{} = user) do
    Repo.update_all(where(User, id: ^user.id), set: [device_card_closed: true])
    # Their other open pages.
    Wx.Api.Broadcast.user_changed(user.id)
    :ok
  end
end
