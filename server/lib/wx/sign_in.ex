defmodule Wx.Mailer do
  use Swoosh.Mailer, otp_app: :wxnderlist
  require Logger

  @doc "Whether this server sends email (without a provider, mail only goes to the log)."
  def on?, do: Application.get_env(:wxnderlist, __MODULE__)[:adapter] != Swoosh.Adapters.Logger

  @kinds ~w(sign_in new_sign_in ways_in_changed add_email delete_account invitation notification reminder report diagnostic alert test)

  @doc "The kinds of email `send/2` counts (`wx_emails_count` in Wx.Metrics)."
  def kinds, do: @kinds

  @doc """
  Sends an email, like `deliver/1`, and logs it when sending fails (who it was for, the subject, why).
  `kind` (one of `kinds/0`) labels the `[:wx, :email, :sent]` event with its result (`ok`, `error`).
  """
  def send(%Swoosh.Email{} = email, kind) when kind in @kinds do
    result =
      try do
        deliver(email)
      rescue
        e -> {:error, e}
      end

    :telemetry.execute([:wx, :email, :sent], %{count: 1}, %{kind: kind, result: if(match?({:ok, _}, result), do: "ok", else: "error")})

    with {:error, reason} = error <- result do
      Logger.error("email failed: kind=#{kind} reason=#{failure_reason(reason, email)}")
      error
    end
  end

  # The reason, without the address it went to (the log line is kept by Wx.Errors and shown by
  # /_status), and never the subject (an invitation's names a list).
  @doc false
  def failure_reason(reason, %Swoosh.Email{} = email) do
    Enum.reduce(email.to, inspect(reason), fn {_, address}, text -> String.replace(text, address, "<address>") end)
    |> String.replace(~r/[^\s@"'<>]+@[^\s@"'<>]+\.[a-zA-Z]{2,}/, "<address>")
    |> String.slice(0, 300)
  end
end

defmodule Wx.SignIn do
  @moduledoc """
  Passwordless sign-in. `start/1` emails a 6-digit code and a link; `finish/2`
  trades the code (from an app) for a device token, and `finish_link/1` trades
  the link (clicked in a browser) the same way. New emails get an account on
  first sign-in.

  Rules: codes last 15 minutes; 5 wrong tries burns a request; at most 5
  requests per email per hour, and 20 wrong tries per email per day (then no
  code works for a day, and its emails have only the link, which can't be guessed: nobody
  can lock someone else out). Codes and links are stored hashed.

  A link's page can also open the app (`app_link/1`). The app gets a ticket instead of the
  link's own token: signed, good for five minutes, and dead once the link is used either way.
  """

  import Ecto.Query
  alias Wx.{Accounts, Repo}

  @ttl_minutes 15
  @max_attempts 5
  @max_per_hour 5
  # Wrong codes for one address in a day, across all its requests: past this, no code for it
  # works until the day has passed (the emails have only a link). Guessing a 6-digit code at this rate
  # takes thousands of years; a person mistyping never gets near it.
  @max_wrong_per_day 20

  @doc "A 6-digit code from the strong random source."
  def code do
    <<n::unsigned-integer-size(32)>> = :crypto.strong_rand_bytes(4)
    n |> rem(1_000_000) |> Integer.to_string() |> String.pad_leading(6, "0")
  end

  defmodule Request do
    @moduledoc false
    use Ecto.Schema
    @primary_key {:id, :binary_id, autogenerate: false}
    schema "sign_in_requests" do
      field :email, :string
      field :code_hash, :binary
      field :link_hash, :binary
      field :attempts, :integer, default: 0
      field :expires_at, :utc_datetime_usec
      field :used_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, inserted_at: :created_at, updated_at: false)
    end
  end

  def normalize(email), do: email |> String.trim() |> String.downcase()

  @doc """
  Whether this can be someone's email. Not `.invalid`: the stand-in addresses of guests,
  agents and deleted accounts, whose mail nobody reads.
  """
  def address?(email), do: Regex.match?(~r/^[^\s@]+@[^\s@]+$/, email) and not String.ends_with?(email, ".invalid")

  @doc """
  Emails a code and a link. Returns `{:ok, %{code: code}}` (the code only matters to tests and dev).
  After too many wrong codes today it's only a link: `code: nil, link_only: true`. With
  `code_needed: true` (whoever asks has no use for a link) that's `{:error, :rate_limited}`.
  `ip:` is the network asking (default: the request's, `Wx.Rates.client_ip/0`), for rate limits.
  """
  def start(email, opts \\ []) when is_binary(email) do
    email = normalize(email)
    link_only? = wrong_today(email) >= @max_wrong_per_day

    cond do
      not address?(email) ->
        {:error, {:invalid, "That doesn't look like an email address."}}

      full?(email) or (link_only? and opts[:code_needed] == true) ->
        {:error, :rate_limited}

      (limited = Wx.Rates.check(:sign_in_email, email: email, network: Keyword.get(opts, :ip, Wx.Rates.client_ip()))) != :ok ->
        limited

      # No email on this server: nothing to send, and a code already made
      # for this person (a link, another device) must keep working.
      not email_codes?() ->
        {:ok, %{code: nil, link: nil, sent: false}}

      link_only? ->
        %{link: link} = issue(email, @ttl_minutes)
        mail_code(email, Wx.Emails.sign_in_link(email, link))
        {:ok, %{code: nil, link: link, sent: true, link_only: true}}

      true ->
        %{code: code, link: link} = issue(email, @ttl_minutes)
        mail_code(email, Wx.Emails.sign_in(email, code, link))
        {:ok, %{code: code, link: link, sent: true}}
    end
  end

  # A self-hosted server only mails its own people. An address it doesn't know goes through all
  # the same steps (a code, its tries, the hourly limit) and takes as long, so nobody can tell.
  defp mail_code(address, mail) do
    cond do
      not Wx.SelfHosted.on?() -> Wx.Mailer.send(mail, "sign_in")
      Accounts.get_user_by_email(address) -> Task.start(fn -> Wx.Mailer.send(mail, "sign_in") end)
      true -> Task.start(fn -> :ok end)
    end
  end

  @doc "Whether asking for a code gets one: the server sends email (or shows the code)."
  def email_codes?, do: (Wx.Mailer.on?() or show_codes?()) and not Wx.OIDC.only?()

  def show_codes?, do: Application.get_env(:wxnderlist, :dev_auth, false)

  @no_email "This server doesn't send email. Enter a code from a device you're signed in on (Settings on the web), or ask whoever runs the server for a sign-in link."
  def no_email_message do
    if Wx.OIDC.on?(),
      do: "Sign in on the web with #{Wx.OIDC.name()}. Then choose Settings ▸ Account ▸ Add a Device there, and enter its code here.",
      else: @no_email
  end

  @doc "What to say when only a link was sent."
  def link_only_message do
    sent = if Wx.SelfHosted.on?(), do: "If it's on this server, we emailed a link instead.", else: "We emailed a link instead."
    "Too many wrong codes for this address today. #{sent} Open it to sign in."
  end

  @link_hours 48

  @doc """
  A one-time sign-in link for the person running a server without email to
  send to someone (new people get an account). Good for two days.
  On a self-hosted server only for someone who's on it (`Wx.People`).
  """
  def link_for(email) when is_binary(email) do
    email = normalize(email)

    cond do
      not address?(email) -> {:error, {:invalid, "That doesn't look like an email address."}}
      Wx.SelfHosted.on?() and is_nil(Accounts.get_user_by_email(email)) -> {:error, {:invalid, "#{email} isn't on this server yet."}}
      true -> {:ok, Wx.Emails.url("/sign_in/" <> issue(email, @link_hours * 60).link)}
    end
  end

  @doc "Codes and links for these addresses that nobody has used stop working."
  def forget(emails), do: Repo.delete_all(from r in Request, where: r.email in ^Enum.map(emails, &normalize/1))

  @doc """
  For someone already signed in, to sign in on another device: a code and a link, which
  are one request (using either uses up both). 15 minutes, like emailed ones.
  """
  def for_device(%Wx.User{id: id, email: email}) do
    # Counted by itself: anyone can ask for emails to this address, and mustn't use this up.
    case Wx.Rates.check(:device_code, person: id) do
      :ok ->
        %{code: code, link: link} = issue(email, @ttl_minutes)
        {:ok, %{code: code, link: Wx.Emails.url("/sign_in/" <> link), minutes: @ttl_minutes}}

      _ ->
        {:error, :rate_limited}
    end
  end

  @doc "The code alone (`for_device/1`)."
  def code_for(%Wx.User{} = user), do: with({:ok, %{code: code}} <- for_device(user), do: {:ok, code})

  defp issue(email, minutes) do
    code = code()
    link = :crypto.strong_rand_bytes(24) |> Base.url_encode64(padding: false)
    # A link that lasts days mustn't have a guessable 6-digit code that lasts as long.
    code_hash = if minutes > @ttl_minutes, do: :crypto.strong_rand_bytes(32), else: hash(code)

    Repo.insert!(%Request{
      id: Wx.UUIDv7.generate(),
      email: email,
      code_hash: code_hash,
      link_hash: hash(link),
      expires_at: DateTime.add(DateTime.utc_now(), minutes * 60)
    })

    %{code: code, link: link}
  end

  @doc """
  Trades an emailed code for a token. Options: `:device`, and `:name` (older app builds
  sent one at the code step; newer ones ask after, only when `new_account` says so).

  The result's `new_user` is true for an account made just now; `new_account` is true when
  that account's name is only a guess (the email's local part), so the client asks for one.
  `{:error, :closed}`: the code is right, but the address isn't on this self-hosted server.
  `ip:` is the network asking, for its rate limit.
  """
  def finish(email, code, opts \\ []) when is_binary(email) and is_binary(code) do
    with :ok <- Wx.Rates.check(:sign_in_code, network: opts[:ip]), do: email |> use_code(code, &sign_in(&1, opts)) |> closed()
  end

  # Signing in answered `:closed` inside the transaction, so the code or link is still used up.
  defp closed({:ok, :closed}), do: {:error, :closed}
  defp closed(other), do: other

  @doc "Checks (and uses up) a code without signing anyone in: whoever has it reads that address's mail."
  def confirm(email, code) when is_binary(email) and is_binary(code) do
    with {:ok, :ok} <- use_code(email, code, fn _ -> :ok end), do: :ok
  end

  defp use_code(email, code, fun) do
    email = normalize(email)
    code = String.replace(code, ~r/\s/, "")

    Repo.transaction(fn ->
      request =
        Request
        |> where([r], r.email == ^email and is_nil(r.used_at) and r.expires_at > ^DateTime.utc_now() and r.attempts < @max_attempts)
        |> codes_only()
        |> order_by(desc: :created_at)
        |> limit(1)
        |> lock("FOR NO KEY UPDATE")
        |> Repo.one()

      cond do
        is_nil(request) or wrong_today(email) >= @max_wrong_per_day ->
          Repo.rollback(:expired)

        not Plug.Crypto.secure_compare(request.code_hash, hash(code)) ->
          Repo.update_all(where(Request, id: ^request.id), inc: [attempts: 1])
          {:wrong_code, @max_attempts - request.attempts - 1}

        true ->
          Repo.update_all(where(Request, id: ^request.id), set: [used_at: DateTime.utc_now()])
          fun.(email)
      end
    end)
    |> case do
      {:ok, {:wrong_code, left}} -> {:error, {:wrong_code, left}}
      other -> other
    end
  end

  # Long enough to answer "Open in Wxnderlist?" and the app's question; the page makes a
  # new one before it ends (WxWeb.SessionController.link/2).
  @ticket_seconds 300
  def ticket_seconds, do: @ticket_seconds

  @doc "Who a link (or an app's ticket) signs in, without using it up: `{:ok, email}` or `{:error, :expired}`."
  def peek(token) do
    case Repo.one(live(token)) do
      %Request{email: email} -> {:ok, email}
      nil -> {:error, :expired}
    end
  end

  @doc "Whether a link would still sign in, without using it."
  def link_live?(link), do: match?({:ok, _}, peek(link))

  @doc """
  The link that opens the app and signs in there, for a live link's page. It carries this
  server's address and a ticket: another app could register the same scheme, and a link
  someone was sent can last two days. Writes nothing (the ticket is signed, not stored), so
  opening the page still changes nothing. Nil when the link has expired or was used.
  """
  def app_link(link) do
    with %Request{id: id} <- Repo.one(live(link)), do: Wx.SignInLink.app(Wx.Emails.url(""), ticket(id))
  end

  defp ticket(id), do: Phoenix.Token.sign(WxWeb.Endpoint, "sign-in ticket", id)

  # The unused, unexpired request a link's token or a ticket names.
  defp live(token) when is_binary(token) do
    live = where(Request, [r], is_nil(r.used_at) and r.expires_at > ^DateTime.utc_now())

    case Phoenix.Token.verify(WxWeb.Endpoint, "sign-in ticket", token, max_age: @ticket_seconds) do
      {:ok, id} -> where(live, id: ^id)
      {:error, _} -> where(live, link_hash: ^hash(token))
    end
  end

  defp live(_), do: where(Request, false)

  @doc "Trades a link (clicked in a browser, or given to `wx`) or an app's ticket for a token."
  def finish_link(token, opts \\ []) when is_binary(token) do
    Repo.transaction(fn ->
      request = token |> live() |> lock("FOR NO KEY UPDATE") |> Repo.one()

      if request do
        Repo.update_all(where(Request, id: ^request.id), set: [used_at: DateTime.utc_now()])
        sign_in(request.email, opts)
      else
        Repo.rollback(:expired)
      end
    end)
    |> closed()
  end

  defp sign_in(email, opts) do
    case {Accounts.get_user_by_email(email), Wx.SelfHosted.on?()} do
      {nil, true} -> :closed
      {user, _} -> sign_in(user, email, opts)
    end
  end

  @doc """
  Makes the account for an address shown to be someone's another way (they opened an
  invitation emailed to it: Wx.InviteLinks.join_as_newcomer/2) and signs it in, as a first
  sign-in link would. Call it only when the address has no account and accounts are open
  (not self-hosted).
  """
  def sign_up(email, opts \\ []) when is_binary(email), do: sign_in(nil, email, opts)

  defp sign_in(user, email, opts) do
    {user, new?, guessed?} =
      case user do
        nil ->
          given = blank_to_nil(opts[:name])
          {:ok, user} = Accounts.create_user(%{"email" => email, "name" => given || guess_name(email)})
          {:ok, _} = Wx.SampleList.create(user)
          {user, true, is_nil(given)}

        user ->
          # Someone an admin added, signing in for the first time: new to them.
          case Wx.SelfHosted.on?() && Wx.Security.first_sign_in(user) do
            %{"guessed" => guessed?} -> {user, true, guessed?}
            _ -> {user, false, false}
          end
      end

    Wx.Security.signed_in(user, opts[:device], "email", new?)
    %{user: user, token: Accounts.issue_token(user, opts[:device]), new_user: new?, new_account: guessed?}
  end

  @doc """
  A new account's name until its person gives one: a plausible name from the address
  (Wx.SignInName), else the address's part before the @, capitalized.
  """
  def guess_name(email), do: Wx.SignInName.guess(email) || email |> String.split("@") |> hd() |> String.capitalize()

  defp blank_to_nil(name) when is_binary(name), do: if(String.trim(name) == "", do: nil, else: String.trim(name))
  defp blank_to_nil(_), do: nil

  # Five an hour, whoever asks. Past that, still one more when none of them works any more:
  # otherwise anyone could keep someone out by asking for their address.
  defp full?(email) do
    now = DateTime.utc_now()
    recent = Request |> where([r], r.email == ^email and r.created_at > ^DateTime.add(now, -3600)) |> codes_only()
    Repo.aggregate(recent, :count) >= @max_per_hour and Repo.exists?(where(recent, [r], is_nil(r.used_at) and r.expires_at > ^now))
  end

  # On a self-hosted server a link an admin made (it lasts days, and has no code) neither counts
  # toward the five an hour nor answers a code: either would tell a stranger the address is here.
  defp codes_only(requests) do
    if Wx.SelfHosted.on?(), do: where(requests, [r], r.expires_at < datetime_add(r.created_at, 1, "hour")), else: requests
  end

  defp wrong_today(email) do
    since = DateTime.add(DateTime.utc_now(), -86_400)
    Request |> where([r], r.email == ^email and r.created_at > ^since) |> Repo.aggregate(:sum, :attempts) || 0
  end

  defp hash(value), do: :crypto.hash(:sha256, value)
end

defmodule Wx.Emails do
  @moduledoc "The emails the server sends."
  import Swoosh.Email

  defp from, do: Application.get_env(:wxnderlist, :mail_from)
  def url(path), do: Application.get_env(:wxnderlist, :public_url) <> path

  def sign_in(email, code, link) do
    new()
    |> to(email)
    |> from(from())
    |> subject("Your Wxnderlist code: #{code}")
    |> text_body("""
    Your sign-in code is #{code}

    Or open this link to sign in, in the app or on the web:
    #{url("/sign_in/#{link}")}

    You can use the code or the link once. They expire after 15 minutes. If you didn't ask to sign in, ignore this email.
    """)
  end

  def sign_in_link(email, link) do
    new()
    |> to(email)
    |> from(from())
    |> subject("Your Wxnderlist sign-in link")
    |> text_body("""
    Open this link to sign in, in the app or on the web:
    #{url("/sign_in/#{link}")}

    There were too many wrong codes for this address today, so there's no code in this email. You can use the link once. It expires after 15 minutes. If you didn't ask to sign in, ignore this email.
    """)
  end

  # Who asked isn't named: anyone can type any name, and this goes to an address that may not be theirs.
  def add_email(email, link) do
    new()
    |> to(email)
    |> from(from())
    |> subject("Add this email to your Wxnderlist account")
    |> text_body("""
    Someone asked to add #{email} to their Wxnderlist account. If that was you, open this link and confirm, signed in to that account:
    #{link}

    Then this email signs in to that account, and invitations sent to it find it. The link works for a day. If you didn't ask for this, ignore this email; nothing changes.
    """)
  end

  def delete_account(user, code) do
    new()
    |> to_user(user)
    |> subject("Code to delete your Wxnderlist account: #{code}")
    |> text_body("""
    To delete your Wxnderlist account, enter this code in the app: #{code}

    Deleting your account deletes your lists and to-dos. Lists you share with others go to the longest-standing member. This can't be undone, so export first if you want a copy.

    The code can be used once and expires after 15 minutes. If you didn't ask to delete your account, ignore this email; your account is safe. You may want to sign other devices out in Settings ▸ Account (#{url("/app/settings/account")}).
    """)
  end

  def test(email) do
    new()
    |> to(email)
    |> from(from())
    |> subject("Wxnderlist test email")
    |> text_body("""
    This is a test email from the Wxnderlist server at #{url("/")}.

    If you can read this, email works.
    """)
  end

  defp to_user(email, user), do: email |> to({user.name, user.email}) |> from(from())

  def new_sign_in(user, device, method) do
    new()
    |> to_user(user)
    |> subject("New sign-in to Wxnderlist")
    |> text_body("""
    Someone signed in to your Wxnderlist account on #{device || "a new device"}#{if method == "email", do: "", else: " with #{Wx.Security.method(method)}"}.

    If that was you, there's nothing to do. If not, sign that device out in Settings ▸ Account (#{url("/app/settings/account")}).
    """)
  end

  def ways_in_changed(user, said) do
    new()
    |> to_user(user)
    |> subject("A way to sign in to your Wxnderlist account changed")
    |> text_body("""
    #{said}.

    If that was you, there's nothing to do. If not, someone else is signed in to your account: sign out the devices you don't know, and check your emails, in Settings ▸ Account (#{url("/app/settings/account")}).
    """)
  end

  defp task_link(task), do: url("/app/lists/#{task.list_id}?task=#{task.id}")

  @footer "\n\n—\nTurn these emails off in Wxnderlist's settings (email notifications)."

  def joined(user, joiner_name, title) do
    new()
    |> to_user(user)
    |> subject("#{joiner_name} joined “#{title}”")
    |> text_body("""
    #{joiner_name} joined “#{title}” with your invite link.

    You can change their role, or turn the link off, in the sharing panel:
    #{url("/app")}
    """)
  end

  @doc "To an address with no account: who invited them, and their own link (it works once, for 30 days)."
  def emailed_invitation(email, from_name, title, kind, link) do
    new()
    |> to(email)
    |> from(from())
    |> subject("#{from_name} invited you to “#{title}” on Wxnderlist")
    |> text_body("""
    #{from_name} invited you to the #{kind} “#{title}” on Wxnderlist, a list app for sharing lists.

    Open this link to join. You'll make an account if you don't have one yet:
    #{link}

    The link is only for you. It works once, for 30 days.

    If you don't know #{from_name}, you can ignore this email.
    """)
  end

  def invitation(user, from_name, title, kind) do
    new()
    |> to_user(user)
    |> subject("#{from_name} invited you to “#{title}”")
    |> text_body("""
    #{from_name} invited you to the #{kind} “#{title}” on Wxnderlist.

    Accept or decline in the app, or on the web: #{url("/app")}
    """)
  end

  def comment(user, from_name, task, text) do
    new()
    |> to_user(user)
    |> subject("#{from_name} commented on “#{task.title}”")
    |> text_body("#{from_name}: #{text}\n\n#{task_link(task)}" <> @footer)
  end

  def mentioned(user, from_name, task, text) do
    new()
    |> to_user(user)
    |> subject("#{from_name} mentioned you on “#{task.title}”")
    |> text_body("#{from_name}: #{text}\n\n#{task_link(task)}" <> @footer)
  end

  def chat_mentioned(user, from_name, said), do: chat(user, "#{from_name} mentioned you in “#{said.list.title}”", from_name, said)
  def chat_answered(user, from_name, said), do: chat(user, "#{from_name} answered in “#{said.list.title}”", from_name, said)

  # A message in a list's chat (Wx.ChatPane.said/2).
  defp chat(user, subject, from_name, said) do
    new()
    |> to_user(user)
    |> subject(subject)
    |> text_body("#{from_name}: #{said.words}\n\n#{url("/app/lists/#{said.list.id}?chat=1")}" <> @footer)
  end

  def assigned(user, from_name, task) do
    due = if task.due_date, do: " (due #{Calendar.strftime(task.due_date, "%a %b %-d")})", else: ""

    new()
    |> to_user(user)
    |> subject("#{from_name} assigned you “#{task.title}”")
    |> text_body("#{from_name} assigned you “#{task.title}”#{due}.\n\n#{task_link(task)}" <> @footer)
  end

  def reminder(user, task) do
    new()
    |> to_user(user)
    |> subject("Reminder: #{task.title}")
    |> text_body("“#{task.title}”\n\n#{task_link(task)}" <> @footer)
  end
end
