defmodule WxWeb.SettingsPane do
  @moduledoc """
  Settings on the web, all but Agents (`AgentsPane`), People and This Server (`PeoplePane`): the
  right side of the dialog (`WxWeb.SettingsPage`). `AppLive` reads the address and says which section.

  What isn't in the database (a new sign-in link, a new calendar link, what just happened) belongs
  to the section it's in, and goes when you leave it.
  """

  use WxWeb, :live_component
  alias Wx.Web
  alias WxWeb.SettingsPage

  @smart ~w(assigned starred today tomorrow agents all completed)
  # Imports from other apps are read into memory (all the files together); a backup isn't (Wx.Backup).
  @max_import 50_000_000

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(epoch: 0, section: nil)
     |> forget()
     |> allow_upload(:wunderlist, accept: ~w(.json .csv .wxbackup .zip), max_entries: 20, max_file_size: Wx.Backup.max_upload())
     |> assign(import_source: "todoist")
     # The tip jar (docs/tip-jar.md); Stripe sends people back with ?thanks=1.
     |> assign(tip_jar: Wx.TipJar.config())
     |> allow_upload(:picture, accept: ~w(.jpg .jpeg .png .heic .webp), max_entries: 1, max_file_size: Wx.Accounts.avatar_bytes(), external: &presign/2, auto_upload: true, progress: &progress/3)}
  end

  # The sign-in link's time is up (AppLive passes the message on).
  @impl true
  def update(%{device_expired: link}, socket) do
    {:ok, if(match?(%{link: ^link}, socket.assigns.device), do: assign(socket, device: nil), else: socket)}
  end

  # Another section, or something changed (AppLive's `loads`): read it again.
  def update(%{at: at} = assigns, socket) do
    socket = if at.section == socket.assigns.section, do: socket, else: socket |> forget() |> drop_files()

    {:ok,
     socket
     |> assign(current_user: assigns.current_user, section: at.section, thanks: at.params["thanks"] == "1", device_id: Wx.Security.device_id(assigns.token))
     |> load()
     |> drop_used_device()}
  end

  # What the section that was open showed only there.
  defp forget(socket), do: assign(socket, calendar_url: nil, message: nil, confirm_delete: nil, delete_problem: nil, delete_dev_code: nil, device: nil, device_problem: nil, email_note: nil, email_link: nil)

  defp load(socket) do
    user = Wx.Repo.get!(Wx.User, socket.assigns.current_user.id)
    settings = Map.new(Wx.Setting.allowed(), fn {key, _} -> {key, Web.setting(user, key, Wx.Setting.default(key))} end)
    # Never chose an appearance: an older dark theme stays dark.
    settings = Map.put(settings, "appearance", Web.setting(user, "appearance", Wx.Theme.default_appearance(settings["theme"])))
    # An older theme's name shows as the theme it became.
    settings = Map.update!(settings, "theme", &Wx.Theme.get(&1).name)
    assign(socket, user: user, settings: settings, has_calendar: Wx.McpUrls.has_calendar?(user),
      emails: Wx.UserEmails.list(user), email_max: Wx.UserEmails.max(),
      devices: Wx.Security.devices(user), events: Wx.Security.events(user, 50), blocks: Wx.Blocks.list(user))
  end

  # Files chosen for an import that wasn't started.
  defp drop_files(socket), do: Enum.reduce(socket.assigns.uploads.wunderlist.entries, socket, &cancel_upload(&2, :wunderlist, &1.ref))

  # The device signed in (it's in the list below now): the link and code did their work.
  defp drop_used_device(%{assigns: %{device: %{link: link}}} = socket) do
    if Wx.SignIn.link_live?(link |> String.split("/") |> List.last()), do: socket, else: assign(socket, device: nil)
  end

  defp drop_used_device(socket), do: socket

  @impl true
  def handle_event("set", %{"key" => key, "value" => value}, socket) do
    user = socket.assigns.current_user

    # Choosing a theme keeps the font on screen (Wx.Theme.settings_to_choose).
    writes =
      if key == "theme",
        do: Wx.Theme.settings_to_choose(Web.setting(user, "theme", nil), Web.setting(user, "font", nil), value),
        else: [{key, value}]

    result = Enum.reduce_while(writes, {:ok, nil}, fn {k, v}, _ -> if match?({:error, _}, r = Web.set_setting(user, k, v)), do: {:halt, r}, else: {:cont, r} end)

    # A failed write: redraw the controls (a new epoch) so a clicked value doesn't stick.
    socket = if match?({:error, _}, result), do: assign(socket, epoch: socket.assigns.epoch + 1), else: socket
    socket = socket |> assign(message: elem_message(result)) |> load()
    # A new theme's sound, when completing makes one.
    heard? = key == "theme" and not match?({:error, _}, result) and socket.assigns.settings["sounds"] == "true"
    {:noreply, if(heard?, do: push_event(socket, "theme-sound", %{sound: Wx.Theme.get(value).sound}), else: socket)}
  end

  # Leaving the field sends its value; Return sends the form.
  def handle_event("rename", %{"value" => name}, socket), do: handle_event("rename", %{"name" => name}, socket)

  def handle_event("rename", %{"name" => typed}, socket) do
    # The current revision: the user row is bumped by every change to their lists.
    user = Wx.Repo.get!(Wx.User, socket.assigns.current_user.id)
    name = String.trim(typed)

    result = if name in ["", user.name], do: :same, else: Web.api(user, "PUT", "users/#{user.id}", %{"revision" => user.revision, "name" => name})
    socket = if result == :same, do: socket, else: assign(socket, message: elem_message(result, "Saved."))
    socket = load(socket)
    # What's typed isn't the name (emptied, or refused): draw the field again.
    {:noreply, if(socket.assigns.user.name == typed, do: socket, else: assign(socket, epoch: socket.assigns.epoch + 1))}
  end

  # Blocked people (docs/features.md, Report and block): unblocking lets their invitations through again.
  def handle_event("unblock", %{"id" => id}, socket) do
    user = socket.assigns.current_user

    result =
      case Enum.find(socket.assigns.blocks, &(&1.id == id)) do
        nil -> {:error, "That's gone."}
        block -> Web.api(user, "DELETE", "blocks/#{id}", %{"revision" => block.revision})
      end

    {:noreply, socket |> assign(message: elem_message(result)) |> load()}
  end

  def handle_event("revoke_device", %{"id" => id}, socket) do
    Wx.Security.revoke_device(socket.assigns.current_user, id)
    {:noreply, load(socket)}
  end

  def handle_event("validate_import", params, socket), do: {:noreply, assign(socket, import_source: params["source"] || socket.assigns.import_source)}

  def handle_event("import", params, socket) do
    user = socket.assigns.current_user
    source = params["source"] || socket.assigns.import_source

    # A backup is restored straight from the uploaded file on disk (it can be
    # gigabytes); other imports are read into memory, so they stay smaller.
    first = List.first(socket.assigns.uploads.wunderlist.entries)
    # The sizes as the browser gave them; each file is measured again before it's read.
    too_large = source != "wxnderlist" and socket.assigns.uploads.wunderlist.entries |> Enum.map(& &1.client_size) |> Enum.sum() > @max_import

    files =
      consume_uploaded_entries(socket, :wunderlist, fn %{path: path}, entry ->
        cond do
          source == "wxnderlist" and entry.ref == first.ref -> {:ok, %{"name" => entry.client_name, "restored" => Wx.Backup.restore(user, path)}}
          source == "wxnderlist" -> {:ok, %{"name" => entry.client_name}}
          too_large or File.stat!(path).size > entry.client_size -> {:ok, %{"name" => entry.client_name, "too_large" => true}}
          true -> {:ok, %{"name" => entry.client_name, "content" => File.read!(path)}}
        end
      end)

    result =
      cond do
        files == [] ->
          {:error, 422, %{message: "Choose the exported file first."}}

        source == "wxnderlist" ->
          case Enum.find_value(files, & &1["restored"]) do
            {:ok, counts} ->
              {:ok, %{restored: counts}}

            error ->
              error
          end

        Enum.any?(files, & &1["too_large"]) ->
          {:error, 413, %{message: "Imports can be up to #{div(@max_import, 1_000_000)} MB."}}

        source == "wunderlist" ->
          case Jason.decode(hd(files)["content"]) do
            {:ok, backup} -> Wx.Api.Router.call("POST", "import/wunderlist", backup, user)
            _ -> {:error, 422, %{message: "That isn't a JSON file."}}
          end

        true ->
          Wx.Api.Router.call("POST", "import/#{source}", %{"files" => files}, user)
      end

    message =
      case result do
        {:ok, %{restored: r}} -> "Restored #{r[:lists] || 0} lists, #{r[:tasks] || 0} to-dos, #{r[:notes] || 0} notes, #{r[:comments] || 0} comments#{if (r[:messages] || 0) > 0, do: ", #{r[:messages]} chat messages"} and #{r[:files] || 0} files.#{r[:note] && " " <> r[:note]}"
        {:ok, %{lists: l, tasks: t} = r} ->
          "Imported #{l} list#{if l == 1, do: "", else: "s"} and #{t} to-do#{if t == 1, do: "", else: "s"}." <>
            if((r[:skipped] || 0) > 0, do: " #{r.skipped} couldn't be added (there may be too many).", else: "")
        {:error, _, %{message: m}} -> m
        _ -> "That import didn't work."
      end

    {:noreply, assign(socket, message: message)}
  end

  def handle_event("calendar_url", _, socket) do
    {:ok, %{url: url}} = Wx.McpUrls.rotate_calendar(socket.assigns.current_user)
    {:noreply, socket |> assign(calendar_url: url) |> load()}
  end

  def handle_event("calendar_off", _, socket) do
    Wx.McpUrls.revoke_calendar(socket.assigns.current_user)
    {:noreply, socket |> assign(calendar_url: nil) |> load()}
  end

  # More emails (Wx.UserEmails): a link goes to the new address; opening it adds it.
  def handle_event("add_email", %{"email" => email}, socket) do
    user = socket.assigns.user

    case Wx.Api.Router.call("POST", "users/#{user.id}/emails", %{"email" => email}, user) do
      {:ok, %{email: address, link: link}} ->
        {:noreply, assign(socket, email_note: "We sent a link to #{address}. Open it to add it to your account (it works for a day).", email_link: link)}

      {:error, _, %{message: message}} ->
        {:noreply, assign(socket, email_note: message, email_link: nil)}

      {:error, _, _} ->
        {:noreply, assign(socket, email_note: "Couldn't add that email. Try again.", email_link: nil)}
    end
  end

  def handle_event("remove_email", %{"email" => email}, socket) do
    user = socket.assigns.user

    case Wx.Api.Router.call("DELETE", "users/#{user.id}/emails", %{"email" => email}, user) do
      {:ok, _} -> {:noreply, socket |> assign(email_note: "#{email} is off your account.", email_link: nil) |> load()}
      {:error, _, %{message: message}} -> {:noreply, assign(socket, email_note: message, email_link: nil)}
      {:error, _, _} -> {:noreply, assign(socket, email_note: "Couldn't remove that email. Try again.", email_link: nil)}
    end
  end

  def handle_event("unlink_apple", _, socket) do
    user = Wx.Repo.get!(Wx.User, socket.assigns.user.id)

    case Wx.Api.Router.call("DELETE", "users/#{user.id}/apple_link", %{}, user) do
      {:ok, _} -> {:noreply, socket |> assign(email_note: "Your Apple ID is unlinked.", email_link: nil) |> load()}
      {:error, _, %{message: message}} -> {:noreply, assign(socket, email_note: message, email_link: nil)}
      {:error, _, _} -> {:noreply, assign(socket, email_note: "Couldn't unlink your Apple ID. Try again.", email_link: nil)}
    end
  end

  def handle_event("unlink_oidc", _, socket) do
    user = Wx.Repo.get!(Wx.User, socket.assigns.user.id)

    case Wx.OIDC.unlink(user) do
      :ok -> {:noreply, socket |> assign(email_note: "#{Wx.OIDC.name()} is unlinked.", email_link: nil) |> load()}
      {:error, message} -> {:noreply, assign(socket, email_note: message, email_link: nil)}
    end
  end

  # Add a device: a link (as a QR code, and to copy) and a code, made when asked.
  def handle_event("add_device", _, socket) do
    user = socket.assigns.user

    case WxWeb.DeviceLink.make(user) do
      {:ok, device} -> {:noreply, assign(socket, device: device, device_problem: nil)}
      {:error, message} -> {:noreply, assign(socket, device: nil, device_problem: message)}
    end
  end

  def handle_event("ask_delete", _, socket), do: {:noreply, assign(socket, confirm_delete: :asked)}

  # Deleting the account: email a code, then type it here (Wx.AccountDeletion).
  def handle_event("send_delete_code", _, socket) do
    case Wx.AccountDeletion.start(socket.assigns.user) do
      {:ok, %{code: code}} ->
        dev = Wx.SignIn.show_codes?() or not Wx.Mailer.on?()
        {:noreply, assign(socket, confirm_delete: :sent, delete_problem: nil, delete_dev_code: dev && code)}

      {:error, :rate_limited} ->
        {:noreply, assign(socket, delete_problem: "Too many codes. Try again in an hour.")}

      {:error, {:invalid, message}} ->
        {:noreply, assign(socket, delete_problem: message)}
    end
  end

  # With no email there's nobody to send a code to: the question was enough (Wx.Guests).
  def handle_event("delete_guest", _, %{assigns: %{user: user}} = socket) do
    with true <- Wx.Guests.guest?(user), {:ok, %{code: code}} <- Wx.AccountDeletion.start(user), :ok <- Wx.AccountDeletion.finish(user, code) do
      {:noreply, redirect(socket, to: "/sign_in")}
    else
      _ -> {:noreply, assign(socket, delete_problem: "Couldn't delete the account. Try again.")}
    end
  end

  def handle_event("delete_account", %{"code" => code}, socket) do
    case Wx.AccountDeletion.finish(socket.assigns.user, code) do
      :ok -> {:noreply, redirect(socket, to: "/sign_in")}
      {:error, {:wrong_code, left}} -> {:noreply, assign(socket, delete_problem: "That code isn't right (#{left} tries left).")}
      {:error, :expired} -> {:noreply, assign(socket, confirm_delete: :asked, delete_problem: "That code has expired. Ask for a new one.")}
      {:error, _} -> {:noreply, assign(socket, delete_problem: "Couldn't delete the account. Try again.")}
    end
  end

  def handle_event("validate_picture", _, socket), do: {:noreply, socket}

  defp elem_message(result, ok \\ nil)
  defp elem_message({:ok, _}, ok), do: ok
  defp elem_message({:error, m}, _), do: m

  # The picture goes straight to storage with a signed URL, then onto the profile.
  defp presign(entry, socket) do
    case Wx.Api.Router.request("POST", "users/#{socket.assigns.user.id}/avatar", %{"content_type" => entry.client_type, "byte_size" => entry.client_size}, socket.assigns.current_user) do
      {:ok, %{upload_url: url, key: key}} -> {:ok, %{uploader: "Storage", url: url, key: key}, socket}
      {:error, _, body} -> {:error, %{reason: body[:message] || "That file couldn't be added."}, assign(socket, message: body[:message])}
    end
  end

  defp progress(:picture, entry, socket) do
    if entry.done? do
      key = consume_uploaded_entry(socket, entry, fn %{key: key} -> {:ok, key} end)
      user = Wx.Repo.get!(Wx.User, socket.assigns.user.id)
      result = Web.api(user, "PUT", "users/#{user.id}", %{"revision" => user.revision, "avatar_key" => key})
      {:noreply, socket |> assign(message: elem_message(result, "Picture updated.")) |> load()}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="wx-settings-pane" id="settings-pane">
    <SettingsPage.section id={"settings-#{@epoch}"} section={@section}>
      <p :if={@message} class="wx-notice" role="status" id="settings-message">{@message}</p>
      {section(@section, assigns)}
    </SettingsPage.section>
    </div>
    """
  end

  # ── The sections ─────────────────────────────────────────────────────────

  defp section(:account, assigns) do
    ~H"""
    <div class="wx-account-head" id="profile">
      <form phx-change="validate_picture" phx-target="#settings-pane" id="picture-form">
        <label class="wx-picture" phx-drop-target={@uploads.picture.ref} title="Click or drop an image to change your picture">
          <WxWeb.AppLive.avatar user={@user} size={72} />
          <span class="wx-picture-badge"><.icon name="icon-camera" /></span>
          <span class="wx-hidden-words">Change Picture</span>
          <.live_file_input upload={@uploads.picture} class="wx-hidden-input" />
        </label>
      </form>
      <%!-- Saved with Return, and on leaving it. --%>
      <form phx-submit="rename" phx-target="#settings-pane" id="name-form">
        <input id="profile-name" name="name" value={@user.name} autocomplete="name" aria-label="Name" placeholder="Your name" phx-blur="rename" phx-target="#settings-pane" />
      </form>
      <p :if={@emails != []} class="wx-quiet" id="primary-email">{@user.email}</p>
    </div>

    <section :if={@emails != []} id="emails">
      <SettingsPage.heading title="Emails" hint="Each one signs you in. Emails from Wxnderlist go to the primary one." />
      <div :for={e <- @emails} class="wx-setting">
        <span class="wx-setting-words"><bdi>{e.email}</bdi></span>
        <span :if={e.main} class="wx-quiet">Primary</span>
        <button :if={length(@emails) > 1} type="button" phx-click="remove_email" phx-target="#settings-pane" phx-value-email={e.email} aria-label={"Remove #{e.email}"}
          data-confirm={"Remove #{e.email}? It won't sign you in any more, and invitations sent to it won't find you."}>Remove…</button>
      </div>
      <form :if={length(@emails) < @email_max} phx-submit="add_email" phx-target="#settings-pane" class="wx-row">
        <input name="email" type="email" placeholder="another@example.com" aria-label="Another email" autocomplete="email" required class="wx-grow" />
        <button>Add Email</button>
      </form>
      <p :if={@email_note} role="status" id="email-note">{@email_note}</p>
      <p :if={@email_link}>This server doesn't send email: <a href={@email_link} class="wx-link">open the link here</a>.</p>
      <%!-- Linked in the apps (Settings ▸ Account). --%>
      <SettingsPage.setting :if={@user.apple_sub} label="Apple ID" id="apple-id">
        <span class="wx-quiet">Linked</span>
        <button type="button" phx-click="unlink_apple" phx-target="#settings-pane" id="unlink-apple"
          data-confirm="Unlink your Apple ID? Sign in with your email from then on.">Unlink…</button>
      </SettingsPage.setting>
      <%!-- A self-hosted server's own provider (Wx.OIDC). --%>
      <SettingsPage.setting :if={Wx.OIDC.on?()} label={Wx.OIDC.name()} id="oidc">
        <span :if={Wx.OIDC.linked?(@user)} class="wx-quiet">Linked</span>
        <button :if={Wx.OIDC.linked?(@user)} type="button" phx-click="unlink_oidc" phx-target="#settings-pane" id="unlink-oidc"
          data-confirm={"Unlink #{Wx.OIDC.name()}? Sign in with your email from then on."}>Unlink…</button>
        <form :if={!Wx.OIDC.linked?(@user)} action="/auth/oidc/link" method="post" id="link-oidc">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <button>Link…</button>
        </form>
      </SettingsPage.setting>
    </section>

    <section id="devices">
      <SettingsPage.heading title="Signed in on" />
      <SettingsPage.setting :for={d <- Enum.sort_by(@devices, &(&1.id != @device_id))} label={if d.id == @device_id, do: "This browser", else: d.name} icon={device_icon(d)} id={"device-" <> d.id}>
        <span class="wx-quiet">{if d.id == @device_id, do: "This device", else: used(d)}</span>
        <button :if={d.id != @device_id} type="button" phx-click="revoke_device" phx-target="#settings-pane" phx-value-id={d.id} aria-label={"Sign out #{d.name}"}
          data-confirm={"Sign out #{d.name}? It stops syncing right away."}>Sign Out…</button>
      </SettingsPage.setting>
      <SettingsPage.setting :if={!@device} label={if Wx.OIDC.on?(), do: "Sign in on your phone or computer", else: "Add a device"} hint="With a QR code or link" icon="icon-plus">
        <button type="button" phx-click="add_device" phx-target="#settings-pane" id="add-device">Add a Device</button>
      </SettingsPage.setting>
      <p :if={@device_problem} class="wx-error" role="alert" id="add-device-problem">{@device_problem}</p>
      <div :if={@device} id="device-link" class="wx-device-link">
        <h3>Add a device</h3>
        <WxWeb.DeviceLink.show device={@device} email={@user.email} />
        <div><button type="button" phx-click="add_device" phx-target="#settings-pane" id="add-device">Make a New Link</button></div>
      </div>
      <details id="activity" phx-mounted={JS.ignore_attributes(["open"])}>
        <summary>Recent Sign-ins</summary>
        <div :for={e <- @events} class="wx-row"><span class="wx-quiet wx-when">{Calendar.strftime(e.created_at, "%b %-d %H:%M")}</span><span class="wx-grow">{Wx.Security.describe(e)}</span></div>
        <p :if={@events == []} class="wx-quiet">Nothing yet.</p>
        <p class="wx-quiet">Devices unused for 90 days are signed out automatically. If you don't recognize one, sign it out.</p>
      </details>
    </section>

    <section id="your-data">
      <SettingsPage.heading title="Your data" />
      <SettingsPage.setting label="Backup" hint="Everything, files included. Import it on any Wxnderlist server." id="backup">
        <a href="/export.wxbackup" class="wx-button">Download</a>
      </SettingsPage.setting>
      <SettingsPage.setting label="Export" hint="A JSON file for another program to read. It can't be imported here." id="export">
        <a href="/export.json" class="wx-button">Export</a>
      </SettingsPage.setting>
      <details id="import" phx-mounted={JS.ignore_attributes(["open"])}>
        <summary>Import…</summary>
        <p class="wx-quiet">Bring in lists from another app, or a backup. Importing twice makes two copies. For Apple Reminders, use the Mac app.</p>
        <form phx-submit="import" phx-change="validate_import" phx-target="#settings-pane" id="import-form" class="wx-import">
          <label for="import-source">From</label>
          <select name="source" id="import-source">
            <option :for={{v, l} <- [{"wxnderlist", "Wxnderlist backup (.wxbackup)"}, {"todoist", "Todoist (CSV, one per project)"}, {"ticktick", "TickTick backup (CSV)"}, {"things", "Things (JSON)"}, {"wunderlist", "Wunderlist backup (JSON)"}]} value={v} selected={v == @import_source}>{l}</option>
          </select>
          <label for={@uploads.wunderlist.ref}>File</label>
          <.live_file_input upload={@uploads.wunderlist} />
          <button>Import</button>
        </form>
        <p :if={Wx.Import.MicrosoftAPI.on?()}><a href="/import/microsoft" class="wx-button" id="import-microsoft">Import from Microsoft To Do…</a></p>
      </details>
      <details :if={@blocks != []} id="blocked" phx-mounted={JS.ignore_attributes(["open"])}>
        <summary>Blocked People…</summary>
        <p class="wx-quiet">People you block can't invite you to lists or shared folders. They aren't told.</p>
        <div :for={b <- @blocks} class="wx-setting" id={"block-#{b.id}"}>
          <span class="wx-setting-words"><bdi>{b.blocked_name || "Someone you blocked"}</bdi><small :if={b.blocked_email}>{b.blocked_email}</small></span>
          <button type="button" phx-click="unblock" phx-target="#settings-pane" phx-value-id={b.id} id={"unblock-#{b.id}"} aria-label={"Unblock #{b.blocked_name}"}>Unblock</button>
        </div>
      </details>
    </section>

    <div class="wx-account-foot">
      <.link href="/sign_out" method="delete" class="wx-button" id="sign-out" data-confirm="Sign out of this browser?">Sign Out…</.link>
      <button :if={!@confirm_delete} type="button" phx-click="ask_delete" phx-target="#settings-pane" class="wx-link-danger" id="ask-delete">Delete Account…</button>
    </div>
    <p :if={!Wx.SelfHosted.on?()} id="legal" class="wx-quiet">
      <a href={Wx.SignInText.text("privacy_url")} target="_blank" rel="noopener" class="wx-link">{Wx.SignInText.text("privacy")}</a> ·
      <a href={Wx.SignInText.text("terms_url")} target="_blank" rel="noopener" class="wx-link">{Wx.SignInText.text("terms")}</a>
    </p>

    <section :if={@confirm_delete} id="delete">
      <SettingsPage.heading title="Delete account" />
      <p>Your lists, to-dos and files are deleted. A list you share goes to whoever has been on it longest. This can't be undone.</p>
      <p class="wx-quiet">To keep a copy, download a backup first. <span :if={!Wx.Guests.guest?(@user)}>We email you a code, so nobody else can do this.</span></p>
      <div :if={@confirm_delete == :asked and Wx.Guests.guest?(@user)}><button type="button" phx-click="delete_guest" phx-target="#settings-pane" class="wx-danger" id="delete-guest">Delete Account</button></div>
      <div :if={@confirm_delete == :asked and not Wx.Guests.guest?(@user)}><button type="button" phx-click="send_delete_code" phx-target="#settings-pane" class="wx-danger" id="send-delete-code">Email Me a Code</button></div>
      <form :if={@confirm_delete == :sent} phx-submit="delete_account" phx-target="#settings-pane" class="wx-row" id="delete-account">
        <label for="delete-code">Code sent to {@user.email}</label>
        <input id="delete-code" name="code" inputmode="numeric" autocomplete="one-time-code" value={@delete_dev_code} required phx-mounted={JS.focus()} />
        <button class="wx-danger">Delete Account</button>
      </form>
      <p :if={@delete_dev_code} class="wx-quiet">This server doesn't email codes. Yours is {@delete_dev_code}.</p>
      <p :if={@delete_problem} class="wx-error" role="alert">{@delete_problem}</p>
    </section>
    """
  end

  defp section(:lists, assigns) do
    ~H"""
    <section id="smart-lists">
      <SettingsPage.heading hint="Automatic shows a list only when there's something in it." />
      <.choice :for={kind <- smart()} key={"smart_list.#{kind}"} label={Web.smart_title(kind)} icon={WxWeb.AppLive.smart_icon(kind)} options={Wx.Setting.options("smart_list.#{kind}")} settings={@settings} />
      <.choice key={Wx.TrashWords.setting()} label={Wx.TrashWords.title()} icon="icon-trash" options={Wx.Setting.options(Wx.TrashWords.setting())} settings={@settings} />
    </section>
    """
  end

  defp section(:notifications, assigns) do
    ~H"""
    <section id="email-me">
      <SettingsPage.heading title="Email" />
      <.switch key="email_notifications" label="Email me when I’m away" hint="Only when Wxnderlist is closed on all devices." settings={@settings} />
    </section>
    <section id="notify-me">
      <SettingsPage.heading title="Notify me about" hint="These choices apply to both push and email." />
      <.switch key="notify_reminders" label="Reminders" settings={@settings} />
      <.switch key="notify_comments" label="Comments and mentions" settings={@settings} />
      <.switch key="notify_activity" label="Shared list activity" settings={@settings} />
    </section>
    <section id="badge">
      <SettingsPage.heading title="Badge" />
      <.choice key="badge" label="App badge" hint="On your iPhone, iPad and Mac." options={Wx.Setting.options("badge")} settings={@settings} />
    </section>
    <section id="calendar">
      <SettingsPage.heading title="Calendar" hint="To-dos with due dates appear as all-day events." />
      <div :if={@calendar_url} class="wx-created-url">
        <label for="calendar-url">Your calendar link</label>
        <div class="wx-row">
          <input id="calendar-url" readonly value={@calendar_url} class="wx-grow" onclick="this.select()" />
          <button type="button" phx-click={JS.dispatch("wx:copy", to: "#calendar-url")}>Copy Link</button>
          <a href={String.replace_prefix(@calendar_url, URI.parse(@calendar_url).scheme <> "://", "webcal://")} class="wx-button wx-primary">Subscribe</a>
        </div>
        <p>Shown only now. Anyone with the link can see those to-dos.</p>
      </div>
      <SettingsPage.setting :if={!@has_calendar} label="Calendar link">
        <button type="button" phx-click="calendar_url" phx-target="#settings-pane" id="calendar-make">Make a Link</button>
      </SettingsPage.setting>
      <SettingsPage.setting :if={@has_calendar} label="Your calendar link is on" hint="A new link replaces the previous one." id="calendar-on">
        <button type="button" phx-click="calendar_url" phx-target="#settings-pane" id="calendar-make">Make a New Link</button>
        <button type="button" phx-click="calendar_off" phx-target="#settings-pane" class="wx-link-danger" id="calendar-off">Turn Off</button>
      </SettingsPage.setting>
    </section>
    """
  end

  defp section(:general, assigns) do
    ~H"""
    <section>
      <.choice key="new_todo_position" label="New to-dos" options={Wx.Setting.options("new_todo_position")} settings={@settings} />
      <.switch key="smart_dates" label="Suggest dates as I type" hint="Try “Call Sam tomorrow at 5pm”." settings={@settings} />
      <.choice key="start_week" label="Week starts on" options={Wx.Setting.options("start_week")} settings={@settings} />
    </section>
    """
  end

  defp section(:appearance, assigns) do
    ~H"""
    <section>
      <.segments key="appearance" label="Appearance" options={Wx.Setting.options("appearance")} settings={@settings} />
      <.choice key="font" label="Font" options={Wx.Setting.options("font")} settings={@settings} />
      <form phx-change="set" phx-target="#settings-pane" id="set-theme" class="wx-theme-cards" style={WxWeb.ThemePreview.shared()}>
        <input type="hidden" name="key" value="theme" />
        <div class="wx-setting"><span class="wx-setting-words" id="theme-label">Theme</span></div>
        <div class="wx-theme-grid" role="radiogroup" aria-labelledby="theme-label">
          <WxWeb.ThemePreview.card :for={name <- Wx.Theme.names()} name={name} chosen={name == @settings["theme"]} font={@settings["font"]} appearance={@settings["appearance"]} />
        </div>
      </form>
      <.switch key="sounds" label="Completion sound" settings={@settings}>
        <button type="button" id="play-sound" class="wx-icon-button" aria-label="Play the completion sound"
          phx-click={JS.dispatch("wx:play", detail: %{sound: Wx.Theme.get(@settings["theme"]).sound})}><.icon name="icon-play-fill" /></button>
      </.switch>
    </section>
    """
  end

  defp section(:support, assigns) do
    assigns = assign(assigns, tips: Wx.TipJar.web?(assigns.tip_jar), iphone: Wx.OtherDevices.get("iphone"), guest: Wx.Guests.guest?(assigns.user))

    ~H"""
    <section :if={@tips} id="tip-jar">
      <p :if={@thanks} role="status"><strong>{Wx.TipJar.words("thanks_title")}</strong> {Wx.TipJar.words("thanks")}</p>
      <p :if={!@thanks}>{Wx.TipJar.words("title")}. {Wx.TipJar.words("intro")}</p>
      <div class="wx-tips">
        <a :for={t <- @tip_jar.web} id={"tip-" <> t.id} href={t.url} target="_blank" rel="noopener" class="wx-tip">
          <span class="wx-tip-symbol" aria-hidden="true">{t.symbol}</span><span class="wx-tip-name">{t.label}</span><span class="wx-tip-price">${t.usd}</span>
        </a>
      </div>
      <p class="wx-quiet">{Wx.TipJar.words("stripe_note")}</p>
    </section>
    <section id="other-devices">
      <SettingsPage.heading title={if @tips, do: Wx.OtherDevices.heading(), else: "Get Wxnderlist"} />
      <div class="wx-setting" id="device-iphone">
        <.icon name="icon-iphone" class="wx-nav-icon" />
        <div class="wx-setting-words">
          <span>{@iphone["name"]}</span>
          <small class="wx-wide-only">Scan with the camera, or open the <a class="wx-link" href={@iphone["url"]} target="_blank" rel="noopener">App Store</a></small>
          <small class="wx-phone-only">{@iphone["note"]}</small>
        </div>
        <%!-- Made by Wx.QRCode from our own link: safe unescaped. --%>
        <div class="wx-qr wx-device-qr wx-wide-only" role="img" aria-label="QR code of the App Store page">{Phoenix.HTML.raw(Wx.QRCode.svg(@iphone["url"]))}</div>
        <a class="wx-button wx-phone-only" href={@iphone["url"]} target="_blank" rel="noopener">App Store</a>
      </div>
      <div :for={d <- Enum.reject(Wx.OtherDevices.all(), &(&1["id"] == "iphone"))} class="wx-setting" id={"device-" <> d["id"]}>
        <.icon name={if d["id"] == "mac", do: "icon-hero-computer-desktop-micro", else: "icon-iphone"} class="wx-nav-icon" />
        <div class="wx-setting-words"><span>{d["name"]}</span><small>{d["note"]}</small></div>
        <a class="wx-button" href={d["url"]} target="_blank" rel="noopener" aria-label={"Download for " <> d["name"]}>Download</a>
      </div>
      <p class="wx-quiet" id="other-devices-sign-in">{Wx.OtherDevices.sign_in(WxWeb.Endpoint.url(), @guest)}</p>
    </section>
    <section id="makers">
      <p class="wx-makers">
        <span>{Wx.OtherDevices.makers()["line"]}</span>
        <a :for={p <- Wx.OtherDevices.makers()["people"]} href={p["url"]} target="_blank" rel="noopener" title={p["handle"]}>
          <img src={~p"/images/people/#{p["id"] <> ".jpg"}"} alt="" width="22" height="22" />{p["name"]}
        </a>
      </p>
    </section>
    """
  end

  defp smart, do: @smart

  # "Today", "Yesterday", "3 days ago", as the apps say it.
  defp used(device), do: Wx.Security.last_used(DateTime.to_date(device.last_used_at || device.created_at), Date.utc_today())

  defp device_icon(device) do
    case Wx.Security.kind(device.name) do
      :phone -> "icon-iphone"
      :tablet -> "icon-ipad"
      :computer -> "icon-hero-computer-desktop-micro"
      :web -> "icon-globe"
      :terminal -> "icon-terminal"
    end
  end

  attr :key, :string, required: true
  attr :label, :string, required: true
  attr :hint, :string, default: nil
  attr :icon, :string, default: nil
  attr :options, :list, required: true
  attr :settings, :map, required: true

  defp choice(assigns) do
    ~H"""
    <form phx-change="set" phx-target="#settings-pane" id={"set-" <> @key}>
      <input type="hidden" name="key" value={@key} />
      <SettingsPage.setting label={@label} icon={@icon} for={"setting-" <> @key} hint={@hint}>
        <select name="value" id={"setting-" <> @key} aria-describedby={@hint && "setting-#{@key}-hint"}>
          <%= for {{label, value}, i} <- Enum.with_index(@options) do %>
            <%!-- The theme's own font, then the others. --%>
            <hr :if={@key == "font" and i == 1} />
            <option value={value} selected={@settings[@key] == value}>{label}</option>
          <% end %>
        </select>
      </SettingsPage.setting>
    </form>
    """
  end

  attr :key, :string, required: true
  attr :label, :string, required: true
  attr :options, :list, required: true
  attr :settings, :map, required: true

  # A choice of a few, all shown at once.
  defp segments(assigns) do
    ~H"""
    <form phx-change="set" phx-target="#settings-pane" id={"set-" <> @key}>
      <input type="hidden" name="key" value={@key} />
      <SettingsPage.setting label={@label} id={"setting-#{@key}-row"}>
        <div class="wx-segmented" role="radiogroup" aria-label={@label}>
          <label :for={{label, value} <- @options}><input type="radio" name="value" value={value} id={"setting-#{@key}-#{value}"} checked={@settings[@key] == value} aria-label={label} /> <span>{label}</span></label>
        </div>
      </SettingsPage.setting>
    </form>
    """
  end

  attr :key, :string, required: true
  attr :label, :string, required: true
  attr :hint, :string, default: nil
  attr :settings, :map, required: true
  slot :inner_block, doc: "Beside the switch."

  defp switch(assigns) do
    ~H"""
    <form phx-change="set" phx-target="#settings-pane" id={"set-" <> @key}>
      <input type="hidden" name="key" value={@key} />
      <input type="hidden" name="value" value="false" />
      <SettingsPage.setting label={@label} for={"setting-" <> @key} hint={@hint}>
        {render_slot(@inner_block)}
        <input type="checkbox" role="switch" class="wx-switch" name="value" value="true" id={"setting-" <> @key} checked={@settings[@key] == "true"} aria-describedby={@hint && "setting-#{@key}-hint"} />
      </SettingsPage.setting>
    </form>
    """
  end
end
