defmodule Wx.MCP.Apps do
  @moduledoc """
  MCP Apps (the `io.modelcontextprotocol/ui` extension, SEP-1865): hosts like
  Claude draw a tool's result with our own HTML, in a sandboxed iframe in the
  chat. See docs/mcp-apps.md.

  One page, `priv/mcp/app.html` (`ui://wxnderlist/app.html`), draws these
  from a tool's structured result:

  - `tasks`: a list's to-dos, tickable, each opening its detail;
  - `task`: one to-do, with its subtasks tickable and its page;
  - `work_queue`: an agent's work queue;
  - `open`: all their lists beside one list's to-dos. It opens beside the chat, so it
    has an address of its own
    (`ui://wxnderlist/home.html`): how a page opens is said once for the page.

  The page writes through the host (`tools/call` with `update_task` and
  `update_subtask`), so a read-only MCP URL can't write from it
  either; it's told it's read-only and draws no checkboxes that work.

  **Negotiation.** UI metadata goes to every client except one that said it
  doesn't draw MCP Apps (`ui?/2`). How a client says so:

  - Handshake clients (protocol 2025-11-25 and earlier) say so in
    `initialize` (`capabilities.extensions["io.modelcontextprotocol/ui"]`).
    The server keeps no sessions, so the answer carries an `Mcp-Session-Id`
    that says "this client draws apps" (`wxui.<uuid>`); the client sends it on
    every later request. Nothing is stored: forging one only gets you the
    `_meta` on tools.
  - Per-request clients (2026-07-28 and later) send their capabilities in
    every request's `_meta["io.modelcontextprotocol/clientCapabilities"]`.

  `resources/read` answers whoever asks (the page holds no data).
  """

  require Logger

  @ext "io.modelcontextprotocol/ui"
  @mime "text/html;profile=mcp-app"
  @uri "ui://wxnderlist/app.html"
  @session_prefix "wxui."
  @no_prefix "wxno."
  @home_uri "ui://wxnderlist/home.html"
  @tools ~w(task tasks work_queue open)

  @external_resource Path.join(:code.priv_dir(:wxnderlist), "mcp/app.html")
  @html File.read!(Path.join(:code.priv_dir(:wxnderlist), "mcp/app.html"))

  def extension, do: @ext
  def mime, do: @mime
  def uri, do: @uri
  def html, do: @html

  @doc """
  The view's colours and font, as the person sees Wx: their theme (an agent's person's, when an
  agent asked), and their light or dark when they always use one, whatever the chat is in. The
  page picks `light` or `dark` by the host's mode; `scheme` says which of the two it got.
  """
  def theme(user) do
    person = Wx.Agents.person(user) || user
    chosen = Wx.Web.setting(person, "theme", nil)
    name = chosen || Wx.Theme.default_name()
    always = Wx.Web.setting(person, "appearance", Wx.Theme.default_appearance(chosen))
    font = Wx.Theme.font(name, Wx.Web.setting(person, "font", "theme"))

    for mode <- ~w(light dark), into: %{} do
      scheme = if always in ~w(light dark), do: always, else: mode
      c = name |> Wx.Theme.set(scheme) |> Wx.ColorSystem.resolve()

      {mode,
       %{
         scheme: scheme,
         font: font,
         bg: c["bg.base"],
         bg2: c["bg.raised"],
         ink: c["fg.primary"],
         ink2: c["fg.secondary"],
         line: c["border.base"],
         accent: c["solid.base"],
         onAccent: c["on.solid"],
         link: c["link"],
         star: c["ribbon"],
         danger: c["fg.danger"]
       }}
    end
  end

  @doc "The tools whose results the page draws."
  def tools, do: @tools

  @doc "Whether a client's capabilities say it draws MCP Apps (HTML ones)."
  def supported?(%{"extensions" => %{@ext => settings}}) when is_map(settings) do
    case settings["mimeTypes"] do
      types when is_list(types) -> @mime in types
      # mimeTypes is required; a client that names the extension without it is taken at its word.
      nil -> true
      _ -> false
    end
  end

  def supported?(_), do: false

  @doc """
  The session id to answer an `initialize` with: `wxui.` when the client said
  it draws apps, `wxno.` when it said what it supports and that wasn't among it.
  """
  def session_id(%{"method" => "initialize", "params" => %{"capabilities" => caps}}) do
    if supported?(caps), do: @session_prefix <> Wx.UUIDv7.generate(), else: @no_prefix <> Wx.UUIDv7.generate()
  end

  def session_id(messages) when is_list(messages), do: Enum.find_value(messages, &session_id/1)
  def session_id(_), do: nil

  @doc """
  Whether to show this request's client the views: yes when its session id or
  its per-request capabilities say it draws apps; no when it said in
  `initialize` that it doesn't (a `wxno.` session) or sends per-request
  capabilities without the extension. A client that sends neither (no session
  id echoed back, no per-request capabilities) gets them, as every client did
  before negotiation: hosts that don't draw apps ignore `_meta` and resources,
  and one that does but doesn't say so still shows the card.
  """
  def ui?(opts, params) do
    session = opts[:session]
    per_request = get_in(params || %{}, ["_meta", "io.modelcontextprotocol/clientCapabilities"])

    cond do
      is_binary(session) and String.starts_with?(session, @session_prefix) -> true
      is_map(per_request) -> supported?(per_request)
      is_binary(session) and String.starts_with?(session, @no_prefix) -> false
      true -> true
    end
  end

  @doc """
  Answers a request: the resources itself, and the rest by `next`, adding the
  extension to `initialize` and the views to `tools/list` for clients that
  draw apps.
  """
  def handle(method, params, opts, next) do
    ui = ui?(opts, params)

    case method do
      "initialize" ->
        supported = supported?(get_in(params, ["capabilities"]) || %{})
        Logger.info("MCP initialize: #{client(params)} apps=#{supported}")

        with {:ok, result} <- next.() do
          {:ok, if(supported, do: advertise(result), else: result)}
        end

      "tools/list" ->
        with {:ok, %{tools: tools} = result} <- next.() do
          # `open` is only its view: nothing for a client that doesn't draw it.
          {:ok, %{result | tools: if(ui, do: Enum.map(tools, &link/1), else: Enum.reject(tools, &(&1.name == "open")))}}
        end

      "resources/list" ->
        {:ok, %{resources: if(ui, do: [resource(), home_resource()], else: [])}}

      "resources/read" ->
        read(params["uri"], opts)

      _ ->
        next.()
    end
  end

  defp advertise(result) do
    update_in(result.capabilities, &(&1 |> Map.put(:resources, %{}) |> Map.update(:extensions, %{@ext => %{}}, fn e -> Map.put(e, @ext, %{}) end)))
  end

  @doc "A tool with its view linked (`_meta.ui.resourceUri`, and the older flat key hosts still read)."
  # `thread`: a person can open it beside a conversation themselves (ChatGPT; docs/mcp-apps.md).
  # Not `global`, which puts it in the assistant's own sidebar.
  # The icon is what ChatGPT shows on its tab.
  def link(%{name: "open"} = tool),
    do: tool |> Map.put(:icons, [%{src: WxWeb.Endpoint.url() <> "/icon-192.png", mimeType: "image/png", sizes: ["192x192"]}]) |> Map.put(:_meta, %{ui: %{resourceUri: @home_uri}, "ui/resourceUri": @home_uri, "openai/ui": %{entrypoints: [%{type: "thread"}]}})

  def link(%{name: name} = tool) when name in @tools,
    do: Map.put(tool, :_meta, %{ui: %{resourceUri: @uri}, "ui/resourceUri": @uri})

  def link(tool), do: tool

  def resource, do: %{uri: @uri, name: "Wxnderlist", description: "A list's to-dos, a to-do, or an agent's work queue, drawn from the tool's result.", mimeType: @mime}

  defp read(@uri, opts) do
    {:ok, %{contents: [%{uri: @uri, mimeType: @mime, text: page(opts), _meta: %{ui: %{prefersBorder: true}}}]}}
  end

  # Beside the chat, not in it: there's room for the lists. (Claude reads `ui`, ChatGPT `openai/ui`.)
  @beside_chat %{availableDisplayModes: ["inline", "fullscreen"], preferredDisplayMode: "fullscreen"}
  defp read(@home_uri, opts) do
    {:ok, %{contents: [%{uri: @home_uri, mimeType: @mime, text: page(opts, true), _meta: %{ui: %{prefersBorder: true, preferredDisplayMode: "fullscreen"}, "openai/ui": @beside_chat}}]}}
  end

  defp read(uri, _opts), do: {:error, -32002, "Resource not found: #{inspect(uri)}"}

  def home_resource, do: %{uri: @home_uri, name: "Wxnderlist: all lists", description: "Every list, and the to-dos of the one that's open.", mimeType: @mime}

  @doc "The page. `home`: the one that shows every list, and fetches them itself when the host gives it nothing."
  def page(opts, home \\ false) do
    marks = if(opts[:read_only], do: ~s( data-read-only="true"), else: "") <> if(home, do: ~s( data-home="true"), else: "")
    if marks == "", do: @html, else: String.replace(@html, "<html>", "<html#{marks}>", global: false)
  end

  @doc "What an assistant says it is, for the log: one line, and not a long one, whatever it sent."
  def client(params) do
    info = if is_map(params["clientInfo"]), do: params["clientInfo"], else: %{}
    "client=#{word(info["name"])}/#{word(info["version"])} protocol=#{word(params["protocolVersion"])}"
  end

  defp word(value) when is_binary(value), do: value |> String.slice(0, 60) |> inspect()
  defp word(_), do: "?"
end
