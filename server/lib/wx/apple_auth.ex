defmodule Wx.AppleAuth do
  @moduledoc """
  Sign in with Apple for the native apps. The app gets an identity token (a
  JWT signed by Apple) and sends it here; we check it against Apple's
  published keys and trade it for a device token like any sign-in.

  Checks: RS256 with a key from Apple's JWKS (by `kid`), issuer
  `https://appleid.apple.com`, audience one of our bundle ids, not expired.
  Native sign-in needs no client secret.

  Every server's people use the same apps, so every server is sent tokens for the same
  audience. The apps therefore put a nonce in the request to Apple, made from the name of
  the server they're signing in to and a secret that they send with the token
  (fixtures/apple_nonce.json). A token with a nonce works here only when it was made for
  one of this server's names (`for_us/2`): one given to another server is no use here.
  Older apps send no nonce, and their tokens are still taken.

  The web app and the Mac download use Apple's web sign-in instead
  (`WxWeb.AppleWebController`; the Mac download can't use the built-in kind,
  Apple allows it only in App Store apps). That needs a Services ID
  (`APPLE_SERVICES_ID`). Its tokens carry the Services ID as their audience,
  so it's accepted here too.
  """

  import Ecto.Query
  alias Wx.{Accounts, Repo, User}

  @issuer "https://appleid.apple.com"

  def audiences do
    # com.myobie.wxnderlist is the apps' older bundle ID.
    Application.get_env(:wxnderlist, :apple_audiences, ["app.wxlist", "com.myobie.wxnderlist"]) ++
      List.wrap(services_id())
  end

  @doc "The Services ID for Apple's web sign-in, or nil when this server doesn't offer it."
  def services_id do
    case Application.get_env(:wxnderlist, :apple_services_id) do
      id when is_binary(id) and id != "" -> id
      _ -> nil
    end
  end

  @doc "Whether this server has Sign in with Apple at all: not a self-hosted one (Wx.SelfHosted)."
  def on?, do: not Wx.SelfHosted.on?()

  def web_on?, do: on?() and services_id() != nil

  @off "This server doesn't have Sign in with Apple. Sign in with your email."
  def off_message, do: @off

  @doc """
  What to tell someone whose identity token didn't pass `verify/1`, with the reason
  (`bad_audience`, `expired`…), so a failure can be told apart without the server's logs.
  """
  def unchecked_message({:error, :off}), do: @off

  def unchecked_message({:error, reason}) when is_atom(reason),
    do: "Apple's sign-in couldn't be checked (#{reason}); try again."

  def unchecked_message(_), do: "Apple's sign-in couldn't be checked; try again."

  @doc """
  The address in a token's claims, lowercased, or nil when there's none or Apple doesn't say
  it's verified: otherwise anyone could claim someone's address through an Apple ID.
  """
  def verified_email(%{"email" => email} = claims) when is_binary(email),
    do: if(claims["email_verified"] in [true, "true"], do: String.downcase(email))

  def verified_email(_claims), do: nil

  @doc """
  Signs in (or up) with an identity token. Returns the same shape as an email sign-in:
  `new_account` is true for a new account Apple gave no name for (its name is a guess).
  `nonce:` (web sign-in) must match the token's nonce. Without it the token is from an
  app, and `secret:` is what the app sent with it (`for_us/2`).
  """
  def sign_in(identity_token, opts \\ []) do
    with {:ok, claims} <- verify(identity_token),
         :ok <- right_nonce(claims, opts) do
      sub = claims["sub"]
      email = verified_email(claims)

      by_sub = Repo.one(from u in User, where: u.apple_sub == ^sub and is_nil(u.deleted_at))
      by_email = email && Accounts.get_user_by_email(email)

      {user, new?, guessed?} =
        cond do
          by_sub ->
            {by_sub, false, false}

          by_email && is_nil(by_email.deleted_at) ->
            Repo.update_all(where(User, id: ^by_email.id), set: [apple_sub: sub])
            # (The email about the new sign-in says it was with Apple.)
            Wx.Security.record(by_email, :apple_linked)
            {by_email, false, false}

          email ->
            given = blank(opts[:name])
            {:ok, user} = Accounts.create_user(%{"email" => email, "name" => given || Wx.SignIn.guess_name(email)})
            Repo.update_all(where(User, id: ^user.id), set: [apple_sub: sub])
            {:ok, _} = Wx.SampleList.create(user)
            {user, true, is_nil(given)}

          true ->
            {nil, false, false}
        end

      if user, do: Wx.Security.signed_in(user, opts[:device], "apple", new?)
      # Apple's authorization code, when there's one: for revoking the sign-in when the account is deleted.
      if user, do: Wx.AppleTokens.keep(user, opts[:code], client_id(claims), opts[:redirect_uri])

      if user,
        do:
          {:ok, %{user: user, token: Accounts.issue_token(user, opts[:device]), new_user: new?, new_account: guessed?}},
        else: {:error, :no_email}
    end
  end

  @doc "Who a token was given to (its audience): the client its authorization code is for."
  def client_id(%{"aud" => aud}) when is_binary(aud), do: aud
  def client_id(%{"aud" => [aud | _]}) when is_binary(aud), do: aud
  def client_id(_claims), do: nil

  defp right_nonce(claims, opts) do
    case Keyword.fetch(opts, :nonce) do
      {:ok, nonce} -> if is_binary(nonce) and claims["nonce"] == nonce, do: :ok, else: {:error, :bad_nonce}
      :error -> for_us(claims, opts[:secret])
    end
  end

  @doc "Checks a token from one of the apps, and that it was made for this server. Returns its claims."
  def verify_from_app(token, secret) do
    with {:ok, claims} <- verify(token), :ok <- for_us(claims, secret), do: {:ok, claims}
  end

  @doc "Whether a token from an app was made for this server. One without a nonce (an older app) could be."
  def for_us(%{"nonce" => nonce}, secret) when is_binary(nonce) and is_binary(secret),
    do: if(Enum.any?(hosts(), &Plug.Crypto.secure_compare(nonce(&1, secret), nonce)), do: :ok, else: {:error, :bad_nonce})

  def for_us(%{"nonce" => nonce}, _secret) when not is_nil(nonce), do: {:error, :bad_nonce}
  def for_us(_claims, _secret), do: :ok

  @doc "The nonce an app puts in its request to Apple for the server at `host`: fixtures/apple_nonce.json."
  def nonce(host, secret), do: :crypto.hash(:sha256, "#{String.downcase(host)}\n#{secret}") |> Base.encode16(case: :lower)

  # The names this server goes by (PHX_HOST and PHX_OTHER_HOSTS).
  defp hosts, do: Application.get_env(:wxnderlist, :hosts) || [WxWeb.Endpoint.host()]

  defp blank(nil), do: nil
  defp blank(s), do: if(String.trim(s) == "", do: nil, else: String.trim(s))

  @doc "Checks an Apple identity token. Returns its claims. `{:error, :off}` on a server without Sign in with Apple."
  def verify(token, now \\ System.system_time(:second)) do
    if on?(), do: check(token, now), else: {:error, :off}
  end

  defp check(token, now) do
    with [h, p, s] <- String.split(token || "", "."),
         {:ok, header} <- decode_json(h),
         {:ok, claims} <- decode_json(p),
         {:ok, signature} <- Base.url_decode64(s, padding: false),
         "RS256" <- header["alg"] || {:error, :bad_alg},
         {:ok, key} <- key_for(header["kid"]),
         true <-
           :public_key.verify("#{h}.#{p}", :sha256, signature, key) || {:error, :bad_signature},
         true <- claims["iss"] == @issuer || {:error, :bad_issuer},
         true <- audience_ok?(claims["aud"]) || {:error, :bad_audience},
         true <- (is_integer(claims["exp"]) and claims["exp"] > now) || {:error, :expired},
         true <- is_binary(claims["sub"]) || {:error, :no_subject} do
      {:ok, claims}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid}
    end
  end

  defp audience_ok?(aud) when is_binary(aud), do: aud in audiences()
  defp audience_ok?(aud) when is_list(aud), do: Enum.any?(aud, &(&1 in audiences()))
  defp audience_ok?(_), do: false

  defp decode_json(part) do
    with {:ok, bin} <- Base.url_decode64(part, padding: false),
         {:ok, map} <- Jason.decode(bin),
         do: {:ok, map},
         else: (_ -> {:error, :invalid})
  end

  # Apple's keys come from Wx.AppleKeys, kept fresh in the background: a sign-in
  # never waits on Apple. A kid we don't have nudges it to fetch (Apple rotated them).
  defp key_for(kid) do
    case Enum.find(Wx.AppleKeys.keys(), &(&1["kid"] == kid)) do
      %{"kty" => "RSA", "n" => n, "e" => e} ->
        {:ok,
         {:RSAPublicKey, :binary.decode_unsigned(Base.url_decode64!(n, padding: false)),
          :binary.decode_unsigned(Base.url_decode64!(e, padding: false))}}

      _ ->
        Wx.AppleKeys.nudge()
        {:error, :unknown_key}
    end
  end
end
