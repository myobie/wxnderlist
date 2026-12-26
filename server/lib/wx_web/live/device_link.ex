defmodule WxWeb.DeviceLink do
  @moduledoc """
  Add a Device on the web: a link (as a QR code, and to copy) and a code that sign another device
  in to this account, made when asked. In Settings ▸ Account, and in the sidebar's "Sign in on your
  phone or computer" (`Wx.OIDC.device_card?/1`).
  """
  use WxWeb, :html

  @doc """
  Makes one, by the route the apps use (Wx.Api.Router, users/:id/sign_in_code). The page is told
  when its time is up: `{:device_expired, link}`.
  """
  def make(user) do
    case Wx.Api.Router.request("POST", "users/#{user.id}/sign_in_code", %{}, user) do
      {:ok, %{code: code, link: link, minutes: minutes}} ->
        Process.send_after(self(), {:device_expired, link}, minutes * 60_000)
        {:ok, %{code: code, link: link, qr: Wx.QRCode.svg(link)}}

      {:error, _, %{message: message}} ->
        {:error, message}
    end
  end

  attr :device, :map, required: true
  attr :email, :string, required: true

  def show(assigns) do
    ~H"""
    <p>Scan this with your phone's camera.</p>
    <%!-- Made by Wx.QRCode from our own link: safe unescaped. --%>
    <div class="wx-qr" role="img" aria-label="QR code of the sign-in link">{Phoenix.HTML.raw(@device.qr)}</div>
    <label for="device-link-value">Or open this link on the other device</label>
    <div class="wx-row">
      <input id="device-link-value" readonly value={@device.link} class="wx-grow" onclick="this.select()" />
      <button type="button" phx-click={JS.dispatch("wx:copy", to: "#device-link-value")}>Copy Link</button>
    </div>
    <p>Or sign in there with {@email} and the code <strong id="device-code-value">{@device.code}</strong></p>
    <p class="wx-quiet">It signs in to your account, so don't send it to anyone. It works once, for 15 minutes.</p>
    """
  end
end
