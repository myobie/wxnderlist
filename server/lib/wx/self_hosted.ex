defmodule Wx.SelfHosted do
  @moduledoc """
  A self-hosted server (`SELF_HOSTED=on`; compose.yaml sets it). Off unless set.

  On, only an admin (or the server's command line, or its own OIDC provider for a group an admin
  named: `Wx.OIDC`) makes accounts (`Wx.People`, docs/self-hosting.md): `Wx.Accounts.create_user/2` refuses everyone else. There's no
  trying it without an account and no Sign in with Apple, and the People page exists.
  """

  def on?, do: Application.get_env(:wxnderlist, :self_hosted, false) == true

  @doc """
  What the apps are told when they connect (`WxWeb.UserChannel`): `%{restored: "…"}` on a
  server put back from a backup, new after each restore (`WX_RESTORED`), so each device can
  ask its person to export, sign out and in again, or keep going. Nothing anywhere else.
  """
  def restored do
    case on?() and Application.get_env(:wxnderlist, :restored) do
      text when is_binary(text) and text != "" -> %{restored: text}
      _ -> %{}
    end
  end

  @ask "Ask whoever runs this server to add you."

  @doc "What someone without an account is told, wherever they tried."
  def ask, do: @ask

  @doc """
  After asking for a code, whether or not the address has an account: a stranger
  can't tell which addresses do.
  """
  def code_sent, do: "If this address is on this server, we emailed it a code. If nothing comes: #{@ask}"

  @doc """
  The answer to inviting an address nobody here has: elsewhere `:not_found`, and the apps
  say to sign up first. Here nobody can, so it says what to do instead.
  """
  def nobody(inviter, why \\ :no_account) do
    cond do
      # Elsewhere the invite emails them a link instead (Wx.InviteLinks.email_invitation/6); for
      # someone who blocked the inviter it answers the same and sends nothing.
      not on?() -> {:error, {:no_account, why}}
      Wx.People.admin?(inviter) -> {:error, {:invalid, not_here_admin()}}
      true -> {:error, {:invalid, "They aren't on this server yet. Ask an admin to add them."}}
    end
  end

  @doc """
  How the server is doing, for its admins (Settings ▸ This Server): `version`, `database`
  (its version and size, nil when it doesn't answer), and whether `storage` answers, and `email` and
  `push` are set up, and the last `backup` (`Wx.LastBackup`: `{:new | :never | :old | :ok, it or nil}`).
  Never a setting's value.
  """
  def status do
    %{version: Wx.Build.commit(), database: database(), storage: storage(), email: Wx.Mailer.on?(), push: Wx.Push.enabled?(), oidc: oidc(), backup: backup()}
  end

  # The sign-in provider's name and whether it answers; nil when there's none.
  defp oidc, do: if(Wx.OIDC.on?(), do: %{name: Wx.OIDC.name(), working: Wx.OIDC.working?()})

  defp backup do
    last = Wx.LastBackup.get()
    {Wx.LastBackup.state(last), last}
  end

  defp database do
    %{rows: [[version, bytes]]} = Wx.Repo.query!("SELECT split_part(current_setting('server_version'), ' ', 1), pg_database_size(current_database())")
    "Postgres #{version}, #{Wx.Backup.size_text(bytes)}"
  rescue
    _ -> nil
  end

  # Five seconds, or it's down. Unlinked: a client that crashes is storage not answering too.
  defp storage do
    {pid, ref} = spawn_monitor(fn -> exit({:answered, Wx.Storage.working?()}) end)

    receive do
      {:DOWN, ^ref, _, _, {:answered, working}} -> working
      {:DOWN, ^ref, _, _, _} -> false
    after
      5_000 ->
        Process.demonitor(ref, [:flush])
        Process.exit(pid, :kill)
        false
    end
  end

  @doc "Sends a test email and says how it went, in the words of `Wx.Release.send_test_email/1`."
  def test_email(to), do: said(fn -> Wx.Release.send_test_email(to) end)

  @doc "Sends a test notification to this person's devices and says how it went, in the words of `Wx.Release.send_test_push/1`."
  def test_push(email), do: said(fn -> Wx.Release.send_test_push(email) end)

  # What a command-line function prints, as text.
  defp said(fun) do
    {:ok, io} = StringIO.open("")

    Task.async(fn ->
      Process.group_leader(self(), io)
      fun.()
    end)
    |> Task.await(30_000)

    {:ok, {_, text}} = StringIO.close(io)
    String.trim(text)
  end

  def not_here_admin, do: "They aren't on this server yet. Add them on the web, in Settings ▸ People."
end
