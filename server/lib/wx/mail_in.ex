defmodule Wx.MailIn do
  @moduledoc """
  Mail to Wxnderlist: an email becomes a to-do in your Inbox (the subject is
  the title, read like the add field; the text goes on its page). Each account
  has a secret mail URL (`/mail/<secret>`) that takes either a raw email
  (`message/rfc822`, say from `curl --data-binary @message.eml` or a mail
  rule) or an inbound-mail webhook's JSON (Postmark's `Subject`/`TextBody`,
  or `subject`/`text`).
  """

  alias Wx.Api.Router

  @doc "Adds the email as a to-do. Returns `{:ok, task}`, or `{:ok, task, :without_text}` when its text couldn't be kept."
  def add(user, %{subject: subject, text: text}) do
    # Postgres takes no NUL characters.
    subject = subject |> to_string() |> String.replace(<<0>>, "") |> String.trim()
    text = text |> to_string() |> String.replace(<<0>>, "") |> String.replace("\r\n", "\n") |> strip_signature() |> String.trim()
    title = if subject == "", do: text |> String.split("\n", parts: 2) |> hd() |> String.slice(0, 250), else: subject

    if title == "" do
      {:error, :empty}
    else
      inbox = Wx.Repo.get_by!(Wx.List, created_by_id: user.id, is_inbox: true)
      # "tomorrow" is the sender's tomorrow (their synced time zone).
      parsed = Wx.QuickAdd.parse(title, DateTime.utc_now(), Wx.Web.utc_offset(Wx.Web.time_zone(user)), languages: Wx.Web.languages(user))
      id = Wx.UUIDv7.generate()
      {short, rest} = Wx.Task.split_title(parsed.title)

      params =
        %{"id" => id, "list_id" => inbox.id, "title" => short, "starred" => parsed.starred, "due_date" => parsed.due_date,
          "recurrence_type" => parsed.recurrence_type, "recurrence_interval" => parsed.recurrence_interval,
          "recurrence_days" => parsed.recurrence_days}
        |> Enum.reject(fn {_, v} -> is_nil(v) end)
        |> Map.new()

      # A request from outside: rate-limited like any new to-do (Wx.Rates).
      with {:ok, %{object: task}} <- Router.request("POST", "tasks", params, user) do
        case if(text != "" and text != title, do: Wx.Pages.create(user, id, [Wx.PageBlocks.text_block(text)]), else: {:ok, nil}) do
          {:ok, _} ->
            Wx.Pages.write_at_start(user, id, rest)
            {:ok, task}
          _ -> {:ok, task, :without_text}
        end
      end
    end
  end

  # Drops a trailing "-- " signature.
  defp strip_signature(text), do: text |> String.split(~r/\n-- \n/, parts: 2) |> hd()

  @doc "Subject and plain text from a webhook's JSON or a raw email."
  def parse(%{"Subject" => s} = m), do: %{subject: s, text: m["TextBody"] || m["StrippedTextReply"] || ""}
  def parse(%{"subject" => s} = m), do: %{subject: s, text: m["text"] || m["body-plain"] || ""}
  def parse(raw) when is_binary(raw), do: parse_rfc822(raw)
  def parse(_), do: %{subject: "", text: ""}

  @doc "A small RFC 822 reader: headers, MIME multipart, the plain text part, transfer encodings, encoded-word subjects."
  def parse_rfc822(raw) do
    {headers, body} = split(raw)
    %{subject: decode_words(headers["subject"] || ""), text: plain_text(headers, body)}
  end

  defp split(raw) do
    raw = String.replace(raw, "\r\n", "\n")
    [head, body] = case String.split(raw, "\n\n", parts: 2) do
      [h, b] -> [h, b]
      [h] -> [h, ""]
    end

    headers =
      head
      |> String.replace(~r/\n[ \t]+/, " ")
      |> String.split("\n", trim: true)
      |> Enum.reduce(%{}, fn line, acc ->
        case String.split(line, ":", parts: 2) do
          [k, v] -> Map.put_new(acc, String.downcase(String.trim(k)), String.trim(v))
          _ -> acc
        end
      end)

    {headers, body}
  end

  defp plain_text(headers, body) do
    type = headers["content-type"] || "text/plain"

    cond do
      String.starts_with?(String.downcase(type), "multipart/") ->
        case Regex.run(~r/boundary="?([^";]+)"?/i, type) do
          [_, boundary] ->
            parts =
              body
              |> String.split("--" <> boundary)
              |> Enum.drop(1)
              |> Enum.reject(&String.starts_with?(&1, "--"))
              |> Enum.map(&split(String.trim_leading(&1, "\n")))

            Enum.find_value(parts, "", fn {h, b} ->
              t = String.downcase(h["content-type"] || "text/plain")
              cond do
                String.starts_with?(t, "text/plain") -> decode_body(h, b)
                String.starts_with?(t, "multipart/") -> plain_text(h, b) |> nil_if_empty()
                true -> nil
              end
            end)

          _ ->
            ""
        end

      String.starts_with?(String.downcase(type), "text/plain") ->
        decode_body(headers, body)

      true ->
        ""
    end
  end

  defp nil_if_empty(""), do: nil
  defp nil_if_empty(s), do: s

  defp decode_body(headers, body) do
    text =
      case String.downcase(headers["content-transfer-encoding"] || "") do
        "base64" -> body |> String.replace(~r/\s/, "") |> Base.decode64(padding: false) |> then(fn {:ok, b} -> b; _ -> body end)
        "quoted-printable" -> quoted_printable(body)
        _ -> body
      end

    charset(text, headers["content-type"])
  end

  defp quoted_printable(s) do
    s
    |> String.replace(~r/=\n/, "")
    |> then(&Regex.replace(~r/=([0-9A-Fa-f]{2})/, &1, fn _, hex -> <<String.to_integer(hex, 16)>> end))
  end

  # Latin-1 bodies become UTF-8; everything else is taken as UTF-8.
  defp charset(text, type) do
    if type && Regex.match?(~r/charset="?(iso-8859-1|latin1|windows-1252)/i, type),
      do: :unicode.characters_to_binary(text, :latin1),
      else: text
  end

  # =?UTF-8?B?...?= and =?UTF-8?Q?...?= in headers.
  defp decode_words(s) do
    s
    |> String.replace(~r/\?=\s+=\?/, "?==?")
    |> then(&Regex.replace(~r/=\?([^?]+)\?([BbQq])\?([^?]*)\?=/, &1, fn _, cs, enc, data ->
      bytes =
        case String.upcase(enc) do
          "B" -> case Base.decode64(data, padding: false) do
            {:ok, b} -> b
            _ -> data
          end
          "Q" -> data |> String.replace("_", " ") |> quoted_printable()
        end

      charset(bytes, "charset=" <> cs)
    end))
  end
end
