defmodule Wx.LinkPreview do
  @moduledoc """
  A link item's preview (og:image and title) for the web. The apps read pages
  themselves (WxCore LinkPreviews); the web can't fetch other sites from the
  browser, so the server does, for people looking at a link. That reads content
  (the address). Kept in memory by address; never stored or synced.

  The rules are in fixtures/link_preview.json (shared with WxCore).
  Never fetches private, loopback or link-local addresses (outside tests).
  """
  use GenServer

  @table :wx_link_previews
  # Addresses being read now: one row each, so counting them is constant time.
  @reading :wx_link_previews_reading
  @max_bytes 512 * 1024
  @max_reading 16
  # docs/limits.md: at most this many addresses kept (oldest out); a page that couldn't be
  # read is read again after an hour (a 429 now may answer later), one that could after a week.
  @keep 10_000
  # What's kept of each (`bounded/1`): docs/limits.md.
  @max_title 300
  @max_description 1000
  @max_url 2000
  @retry_failed_ms :timer.hours(1)
  @retry_read_ms :timer.hours(24 * 7)

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    :ets.new(@reading, [:named_table, :public, :set])
    {:ok, nil}
  end

  @doc "What's known for this address without fetching: `%{title, image, description, icon}`, or nil (never read, or read too long ago)."
  def cached(url, now \\ now())

  def cached(url, now) when is_binary(url) do
    case :ets.lookup(@table, url) do
      [{^url, preview, at}] ->
        if now - at < if(read?(preview), do: @retry_read_ms, else: @retry_failed_ms), do: preview, else: nil

      [] ->
        nil
    end
  end

  def cached(_, _), do: nil

  defp read?(preview), do: Enum.any?([:title, :image, :description, :icon], &is_binary(preview[&1]))

  @doc "Fetch (once) and remember; `notify` gets `{:link_preview, url}` when it's known."
  def fetch_async(url, notify) when is_binary(url) do
    # Tests never reach the network: they put previews in themselves.
    # Once per address while it's being read (a list's rows ask on every render), and at most
    # @max_reading pages at once on this server: one asked past that is asked again at the next render.
    cond do
      cached(url) || not Application.get_env(:wxnderlist, :link_preview_fetch, true) -> :ok
      byte_size(url) > @max_url -> :ok
      :ets.info(@reading, :size) >= @max_reading -> :ok
      not :ets.insert_new(@reading, {url}) -> :ok
      true ->
        Task.start(fn ->
          try do
            put(url, fetch(url))
          after
            :ets.delete(@reading, url)
          end

          send(notify, {:link_preview, url})
        end)

        :ok
    end
  end

  def put(url, preview, at \\ now()) do
    if byte_size(url) <= @max_url do
      :ets.insert(@table, {url, bounded(preview), at})
      trim(@keep)
    end

    :ok
  end

  @doc """
  What's kept of a preview: a title of 300 characters at most, a description of 1,000,
  and addresses (image, icon) of 2,000 bytes (a longer one is dropped, not cut: a cut
  address goes nowhere). So 10,000 entries stay small, whatever pages say.
  """
  def bounded(preview) when is_map(preview) do
    preview
    |> Map.update(:title, nil, &cut(&1, @max_title))
    |> Map.update(:description, nil, &cut(&1, @max_description))
    |> Map.update(:image, nil, &short_url/1)
    |> Map.update(:icon, nil, &short_url/1)
    |> Map.take([:title, :image, :description, :icon])
  end

  defp cut(text, max) when is_binary(text), do: if(String.length(text) > max, do: String.slice(text, 0, max - 1) <> "…", else: text)
  defp cut(_text, _max), do: nil

  defp short_url(url) when is_binary(url) and byte_size(url) <= @max_url, do: url
  defp short_url(_url), do: nil

  @doc "Past `keep` addresses, drops the oldest: down to 90% of `keep`, so it runs once per many puts."
  def trim(keep) do
    size = :ets.info(@table, :size)

    if size > keep do
      :ets.foldl(fn {url, _, at}, acc -> [{at, url} | acc] end, [], @table)
      |> Enum.sort()
      |> Enum.take(size - div(keep * 9, 10))
      |> Enum.each(fn {_, url} -> :ets.delete(@table, url) end)
    end

    :ok
  end

  @doc "Reads the page. A page that can't be read gives an empty preview."
  def fetch(url, hops \\ 3) do
    with %URI{scheme: scheme, host: host} = uri when scheme in ["http", "https"] and is_binary(host) <- URI.parse(url),
         {:ok, address} <- allowed_address(host),
         {:ok, %{status: status} = reply} <- get(uri, address) do
      cond do
        status == 200 ->
          with_favicon(parse(reply.body, url), url)

        # Each hop is checked again: a public page can't redirect to a private one.
        status in [301, 302, 303, 307, 308] and hops > 0 ->
          case List.keyfind(reply.headers, "location", 0) do
            {_, location} -> fetch(url |> URI.merge(location) |> URI.to_string(), hops - 1)
            _ -> empty()
          end

        true ->
          empty()
      end
    else
      _ -> empty()
    end
  end

  defp empty, do: %{title: nil, image: nil, description: nil, icon: nil}

  # No page image and no icon named: /favicon.ico, if the site answers with a picture there
  # (checked like the page: public addresses only). A link row draws it.
  defp with_favicon(%{image: nil, icon: nil} = preview, url) do
    favicon = url |> URI.merge("/favicon.ico") |> URI.to_string()

    with %URI{host: host} = uri when is_binary(host) <- URI.parse(favicon),
         {:ok, address} <- allowed_address(host),
         {:ok, %{status: 200, headers: headers}} <- get(uri, address),
         {_, "image/" <> _} <- List.keyfind(headers, "content-type", 0) do
      %{preview | icon: favicon}
    else
      _ -> preview
    end
  end

  defp with_favicon(preview, _url), do: preview

  # An OAuth client's document. The name is looked up once; that answer is checked, and is what
  # we connect to (looked up again, it could be a different, private address: DNS rebinding).
  # OAuth metadata must never use the preview-only private network override.
  def client_document(%URI{scheme: "https", host: host} = uri) do
    with {:ok, [ip | _] = ips} <- :inet.getaddrs(String.to_charlist(host), :inet, 3000),
         true <- Enum.all?(ips, &public?/1),
         {:ok, %{status: 200, body: body, headers: headers}} when byte_size(body) < 65536 <- get(uri, ip),
         {"content-type", type} <- List.keyfind(headers, "content-type", 0),
         true <- String.trim(hd(String.split(type, ";"))) == "application/json",
         {:ok, data} <- Jason.decode(body) do
      {:ok, data, headers}
    else
      _ -> :error
    end
  end

  defp allowed_address(host) do
    resolve = Application.get_env(:wxnderlist, :link_preview_resolver, &:inet.getaddrs(String.to_charlist(&1), :inet))

    with {:ok, [first | _] = addresses} <- resolve.(host),
         true <- Application.get_env(:wxnderlist, :link_preview_private_ok, false) or Enum.all?(addresses, &public?/1) do
      {:ok, first}
    else
      _ -> :error
    end
  end

  @timeout 8_000

  # `hostname` keeps the site's name for the Host header and the certificate check.
  defp get(%URI{} = uri, address) do
    deadline = now() + @timeout
    path = (uri.path || "/") <> if(uri.query, do: "?" <> uri.query, else: "")
    headers = [{"user-agent", "Mozilla/5.0 (compatible; Wxnderlist)"}, {"accept-encoding", "identity"}]
    opts = [hostname: uri.host, mode: :passive, protocols: [:http1], transport_opts: [timeout: @timeout]]

    with {:ok, conn} <- Mint.HTTP.connect(String.to_existing_atom(uri.scheme), address, uri.port, opts) do
      try do
        with {:ok, conn, _ref} <- Mint.HTTP.request(conn, "GET", path, headers, nil),
             do: read(conn, %{status: nil, headers: [], body: ""}, deadline)
      after
        Mint.HTTP.close(conn)
      end
    end
  end

  # Stops at @max_bytes (the preview is in the page's head) or at the deadline.
  defp read(conn, reply, deadline) do
    with left when left > 0 <- deadline - now(),
         {:ok, conn, responses} <- Mint.HTTP.recv(conn, 0, left) do
      reply =
        Enum.reduce(responses, reply, fn
          {:status, _, status}, r -> %{r | status: status}
          {:headers, _, headers}, r -> %{r | headers: headers}
          {:data, _, data}, r -> %{r | body: r.body <> data}
          _, r -> r
        end)

      cond do
        byte_size(reply.body) >= @max_bytes -> {:ok, %{reply | body: binary_part(reply.body, 0, @max_bytes)}}
        Enum.any?(responses, &match?({:done, _}, &1)) -> {:ok, reply}
        true -> read(conn, reply, deadline)
      end
    else
      _ -> :error
    end
  end

  defp now, do: System.monotonic_time(:millisecond)

  defp public?({10, _, _, _}), do: false
  defp public?({127, _, _, _}), do: false
  defp public?({0, _, _, _}), do: false
  defp public?({169, 254, _, _}), do: false
  defp public?({172, b, _, _}) when b in 16..31, do: false
  defp public?({192, 168, _, _}), do: false
  defp public?({100, b, _, _}) when b in 64..127, do: false
  defp public?({192, 0, 0, _}), do: false
  defp public?({198, b, _, _}) when b in 18..19, do: false
  defp public?({a, _, _, _}) when a >= 224, do: false
  defp public?({_, _, _, _}), do: true
  # Only IPv4 is looked up; anything else is refused.
  defp public?(_), do: false

  # A name only starts where the one before it ended, so a long run of letters is read once.
  @attribute ~r/(?<![a-zA-Z:_-])([a-zA-Z:_-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/

  # Anyone can write the page, so finding its tags goes through it once, however it's made
  # (a pattern like <title[^>]*>.*?</title> starts over at every <title).
  defp tags(html, lower, name), do: for({at, stop} <- places(lower, "<" <> name, 0), do: binary_part(html, at, stop - at))

  defp places(lower, open, from) do
    case first_place(lower, open, from) do
      {at, stop} -> [{at, stop} | places(lower, open, stop)]
      :nomatch -> []
    end
  end

  defp title(html, lower) do
    with {_, start} <- first_place(lower, "<title", 0),
         {stop, _} <- find(lower, "</title>", start),
         do: binary_part(html, start, stop - start),
         else: (_ -> nil)
  end

  # The next tag that opens with `open` (not one whose name only starts so): where it is, and where it ends.
  defp first_place(lower, open, from) do
    with {at, size} <- find(lower, open, from) do
      if at + size < byte_size(lower) and word?(:binary.at(lower, at + size)) do
        first_place(lower, open, at + size)
      else
        with {close, 1} <- find(lower, ">", at + size), do: {at, close + 1}
      end
    end
  end

  defp find(text, part, from), do: :binary.match(text, part, scope: {from, byte_size(text) - from})
  defp word?(c), do: c in ?a..?z or c in ?0..?9 or c == ?_

  @doc "The preview in a page's HTML (fixtures/link_preview.json)."
  def parse(html, url) do
    # The same bytes in the same places, to find tags in.
    lower = String.downcase(html, :ascii)

    metas =
      tags(html, lower, "meta")
      |> Enum.flat_map(fn tag ->
        attrs =
          Regex.scan(@attribute, tag)
          |> Enum.reduce(%{}, fn m, acc ->
            [_, name | values] = m
            value = Enum.find(values, "", &(&1 != ""))
            Map.put_new(acc, String.downcase(name), value)
          end)

        case {attrs["property"] || attrs["name"], attrs["content"]} do
          {key, content} when is_binary(key) and is_binary(content) -> [{String.downcase(key), decode(content)}]
          _ -> []
        end
      end)

    meta = fn key ->
      Enum.find_value(metas, fn {k, v} -> k == key and String.trim(v) != "" and v end)
    end

    title =
      (meta.("og:title") ||
         case title(html, lower) do
           nil -> nil
           t -> decode(t)
         end)
      |> case do
        nil -> nil
        t -> t |> String.split() |> Enum.join(" ") |> then(&if(&1 == "", do: nil, else: &1))
      end

    image =
      case meta.("og:image") || meta.("og:image:url") || meta.("twitter:image") do
        nil ->
          nil

        raw ->
          resolved = url |> URI.merge(String.trim(raw)) |> URI.to_string()
          if URI.parse(resolved).scheme in ["http", "https"], do: resolved
      end

    description =
      case meta.("og:description") || meta.("description") do
        nil -> nil
        d -> d |> String.split() |> Enum.join(" ") |> then(&if(&1 == "", do: nil, else: &1))
      end

    %{title: title, image: image, description: description, icon: icon(html, lower, url)}
  rescue
    _ -> %{title: nil, image: nil, description: nil, icon: nil}
  end

  # The site's icon (fixtures/link_preview.json): the first apple-touch-icon, else the first
  # rel with the word icon; resolved, http(s) only, SVG skipped.
  defp icon(html, lower, url) do
    links =
      tags(html, lower, "link")
      |> Enum.flat_map(fn tag ->
        attrs =
          Regex.scan(@attribute, tag)
          |> Enum.reduce(%{}, fn m, acc ->
            [_, name | values] = m
            Map.put_new(acc, String.downcase(name), Enum.find(values, "", &(&1 != "")))
          end)

        rel = (attrs["rel"] || "") |> String.downcase() |> String.split()
        href = String.trim(decode(attrs["href"] || ""))
        resolved = if href != "", do: url |> URI.merge(href) |> URI.to_string()
        parsed = resolved && URI.parse(resolved)

        # && throughout: `parsed && … and …` reads as `(parsed && …) and …`, which raises for a
        # <link> without href.
        if parsed && parsed.scheme in ["http", "https"] && String.downcase(attrs["type"] || "") != "image/svg+xml" &&
             not String.ends_with?(String.downcase(parsed.path || ""), ".svg") do
          [{rel, resolved}]
        else
          []
        end
      end)

    Enum.find_value(links, fn {rel, href} -> (("apple-touch-icon" in rel) or ("apple-touch-icon-precomposed" in rel)) && href end) ||
      Enum.find_value(links, fn {rel, href} -> "icon" in rel && href end)
  end

  defp decode(s) do
    s
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
    |> String.replace("&#x27;", "'")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&amp;", "&")
  end
end
