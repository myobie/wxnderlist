defmodule Wx.LinkPreviewTest do
  @moduledoc "Link previews match fixtures/link_preview.json (shared with WxCore)."
  # Not async: trim/1 works on the one shared table.
  use ExUnit.Case, async: false

  @fixture Path.expand("../../../fixtures/link_preview.json", __DIR__) |> File.read!() |> Jason.decode!()

  for c <- @fixture["cases"] do
    test "parse: #{c["name"]}" do
      c = unquote(Macro.escape(c))
      assert Wx.LinkPreview.parse(c["html"], c["url"]) == %{title: c["title"], image: c["image"], description: c["description"], icon: c["icon"]}
    end
  end

  test "a page made to be slow to read is read at once" do
    n = 512 * 1024
    fill = fn part -> String.duplicate(part, div(n, byte_size(part))) end

    for part <- ["<title>", "<title ", "<titles", "<meta ", "<metas", "<link ", "a"], {before, rest} <- [{"", ""}, {"<meta ", ">"}, {"<link rel=", "='"}] do
      {us, _} = :timer.tc(fn -> Wx.LinkPreview.parse(before <> fill.(part) <> rest, "https://example.com/") end)
      assert us < 2_000_000, "#{before}#{part}… took #{div(us, 1000)} ms"
    end
  end

  test "private and loopback addresses aren't fetched" do
    assert Wx.LinkPreview.fetch("http://127.0.0.1:4002/") == %{title: nil, image: nil, description: nil, icon: nil}
    assert Wx.LinkPreview.fetch("http://localhost/") == %{title: nil, image: nil, description: nil, icon: nil}
    assert Wx.LinkPreview.fetch("file:///etc/passwd") == %{title: nil, image: nil, description: nil, icon: nil}
  end

  test "a page that couldn't be read is read again after an hour; one that could, after a week" do
    hour = :timer.hours(1)
    failed = "https://example.com/429-#{System.unique_integer([:positive])}"
    read = "https://example.com/read-#{System.unique_integer([:positive])}"
    now = System.monotonic_time(:millisecond)
    Wx.LinkPreview.put(failed, %{title: nil, image: nil, description: nil, icon: nil}, now - hour + 1_000)
    Wx.LinkPreview.put(read, %{title: "Read", image: nil, description: nil, icon: nil}, now - hour - 1_000)
    assert Wx.LinkPreview.cached(failed, now) == %{title: nil, image: nil, description: nil, icon: nil}
    assert Wx.LinkPreview.cached(failed, now + 2_000) == nil
    assert %{title: "Read"} = Wx.LinkPreview.cached(read, now)
    assert Wx.LinkPreview.cached(read, now + 7 * 24 * hour) == nil
  end

  test "past its limit the table drops the oldest addresses first" do
    old = for i <- 1..3, do: "https://example.com/old-#{i}-#{System.unique_integer([:positive])}"
    # Older than any real entry: the monotonic clock can itself be far below zero (it is on most machines).
    oldest = System.monotonic_time(:millisecond) - 1_000_000_000_000
    for {url, i} <- Enum.with_index(old), do: :ets.insert(:wx_link_previews, {url, %{title: "x"}, oldest + i})
    size = :ets.info(:wx_link_previews, :size)
    # Down to 90% of the limit: with a limit of size - 2 that's at least the two oldest.
    Wx.LinkPreview.trim(size - 2)
    assert :ets.lookup(:wx_link_previews, Enum.at(old, 0)) == []
    assert :ets.lookup(:wx_link_previews, Enum.at(old, 1)) == []
    assert :ets.info(:wx_link_previews, :size) <= div((size - 2) * 9, 10)
  end
end
