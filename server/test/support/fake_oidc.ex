defmodule Wx.FakeOIDC do
  @moduledoc """
  A pretend OIDC provider for tests: a real web server on a port of its own, with its own signing
  key. `answer/1` says what the next sign-ins get, also wrong answers.
  """
  use Plug.Router
  import ExUnit.Callbacks, only: [start_supervised!: 2]
  import Wx.SelfHostedHelpers, only: [setting: 2]

  plug Plug.Parsers, parsers: [:urlencoded]
  plug :match
  plug :dispatch

  @client "wx"
  @secret "shhh"

  @doc "Starts it and turns OIDC on (with these settings) for the rest of the test. `says`: more of what it says about itself."
  def start!(settings \\ [], says \\ %{}) do
    {:ok, _} = Agent.start_link(fn -> %{} end, name: __MODULE__)
    key = JOSE.JWK.generate_key({:rsa, 2048})
    {:ok, server} = Bandit.start_link(plug: __MODULE__, port: 0, ip: {127, 0, 0, 1}, startup_log: false)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    issuer = "http://127.0.0.1:#{port}"
    Agent.update(__MODULE__, fn _ -> %{issuer: issuer, key: key, claims: %{}, userinfo: nil, codes: %{}, sign_with: key, scopes: ~w(openid profile email groups), says: says, pushed: %{}} end)
    setting(:oidc, Keyword.merge([issuer: issuer, client_id: @client, client_secret: @secret, name: "Pocket ID", group: nil, only: false], settings))
    for child <- Wx.OIDC.children(), do: start_supervised!(child, id: Wx.OIDC.Provider)
    ready(200)
    issuer
  end

  defp ready(0), do: raise("the pretend provider never answered")
  defp ready(n), do: Wx.OIDC.working?() || (Process.sleep(10) && ready(n - 1))

  @doc "What sign-ins from now on answer: `claims:` over the usual ones (nil leaves one out), `userinfo:`, `sign_with:`, `down:`."
  def answer(changes), do: Agent.update(__MODULE__, &Map.merge(&1, Map.new(changes)))

  @doc "The person signs in there: the address the browser is sent back to, for the address it was sent to."
  def approve(url) do
    %URI{query: query} = URI.parse(url)
    asked = URI.decode_query(query)
    asked = Agent.get(__MODULE__, & &1.pushed[asked["request_uri"]]) || asked
    code = "code-#{System.unique_integer([:positive])}"
    Agent.update(__MODULE__, &put_in(&1.codes[code], asked))
    {asked, %{"code" => code, "state" => asked["state"]}}
  end

  def other_key, do: JOSE.JWK.generate_key({:rsa, 2048})

  defp state, do: Agent.get(__MODULE__, & &1)
  defp json(conn, status, body), do: conn |> put_resp_content_type("application/json") |> send_resp(status, Jason.encode!(body))

  get "/.well-known/openid-configuration" do
    %{issuer: issuer, scopes: scopes, says: says} = state()
    says = if says[:pushes], do: says |> Map.delete(:pushes) |> Map.put(:pushed_authorization_request_endpoint, issuer <> "/par"), else: says

    json(conn, 200, Map.merge(%{
      issuer: issuer, authorization_endpoint: issuer <> "/authorize", token_endpoint: issuer <> "/token", userinfo_endpoint: issuer <> "/userinfo",
      jwks_uri: issuer <> "/jwks", scopes_supported: scopes, response_types_supported: ["code"], subject_types_supported: ["public"],
      id_token_signing_alg_values_supported: ["RS256"], code_challenge_methods_supported: ["S256"], grant_types_supported: ["authorization_code"]
    }, says))
  end

  # The browser's request, sent by the server beforehand (RFC 9126).
  post "/par" do
    if by_secret?(conn) do
      uri = "urn:pushed:#{System.unique_integer([:positive])}"
      asked = conn.body_params
      Agent.update(__MODULE__, &put_in(&1.pushed[uri], asked))
      json(conn, 201, %{request_uri: uri, expires_in: 60})
    else
      json(conn, 401, %{error: "invalid_client"})
    end
  end

  # The client is set up with a secret sent as it is, and nothing else will do.
  defp by_secret?(conn), do: get_req_header(conn, "authorization") == ["Basic " <> Base.encode64("#{@client}:#{@secret}")]

  get "/jwks" do
    {_, key} = state().key |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    json(conn, 200, %{keys: [Map.merge(key, %{"kid" => "one", "use" => "sig", "alg" => "RS256"})]})
  end

  post "/token" do
    state = state()
    {asked, codes} = Map.pop(state.codes, conn.body_params["code"])
    answer(codes: codes)
    challenge = Base.url_encode64(:crypto.hash(:sha256, conn.body_params["code_verifier"] || ""), padding: false)

    cond do
      state[:down] -> json(conn, 503, %{error: "down"})
      not by_secret?(conn) -> json(conn, 401, %{error: "invalid_client"})
      is_nil(asked) or challenge != asked["code_challenge"] or conn.body_params["redirect_uri"] != asked["redirect_uri"] -> json(conn, 400, %{error: "invalid_grant"})
      true -> json(conn, 200, %{access_token: "access", token_type: "Bearer", expires_in: 60, scope: asked["scope"], id_token: token(state, asked)})
    end
  end

  get "/userinfo" do
    json(conn, 200, state().userinfo || %{sub: "ann-1"})
  end

  match _ do
    send_resp(conn, 404, "")
  end

  defp token(state, asked) do
    now = System.system_time(:second)
    usual = %{"iss" => state.issuer, "aud" => @client, "sub" => "ann-1", "iat" => now, "exp" => now + 60, "nonce" => asked["nonce"], "email" => "ann@example.com", "email_verified" => true, "name" => "Ann Avery", "groups" => []}
    claims = usual |> Map.merge(state.claims) |> Map.reject(fn {_, v} -> is_nil(v) end)

    if state.sign_with == :none do
      Enum.map_join([%{alg: "none"}, claims], ".", &Base.url_encode64(Jason.encode!(&1), padding: false)) <> "."
    else
      {_, token} = state.sign_with |> JOSE.JWT.sign(%{"alg" => "RS256", "kid" => "one"}, claims) |> JOSE.JWS.compact()
      token
    end
  end
end
