defmodule WxWeb.MailInTest do
  use WxWeb.ConnCase, async: true

  import Ecto.Query
  import Wx.SyncHelpers

  defp mail_path(user) do
    {:ok, %{url: url}} = Wx.Api.Router.call("POST", "mail_url", %{}, user)
    URI.parse(url).path
  end

  defp inbox_tasks(user) do
    inbox = Wx.Repo.get_by!(Wx.List, created_by_id: user.id, is_inbox: true)
    Wx.Web.tasks(user, {:list, inbox.id})
  end

  # The mail's text is on the to-do's page (never a note row).
  defp note(task) do
    refute Wx.Repo.exists?(from n in Wx.Note, where: n.task_id == ^task.id)
    Wx.Repo.one(from p in Wx.Page, where: p.task_id == ^task.id, select: p.plain_text)
  end

  test "a raw multipart email: encoded subject read like the add field, plain text part on its page, no signature", %{conn: conn} do
    ann = user!("ann")

    raw = """
    From: Bob <bob@example.com>\r
    To: ann@example.com\r
    Subject: =?UTF-8?B?Q2FsbCB0aGUgcGx1bWJlciDinIU=?=\r
     tomorrow\r
    MIME-Version: 1.0\r
    Content-Type: multipart/alternative; boundary="b1"\r
    \r
    --b1\r
    Content-Type: text/plain; charset=utf-8\r
    Content-Transfer-Encoding: quoted-printable\r
    \r
    The kitchen sink is leaking =E2=80=94 call before noon.\r
    \r
    -- \r
    Bob\r
    --b1\r
    Content-Type: text/html; charset=utf-8\r
    \r
    <p>The kitchen sink is leaking</p>\r
    --b1--\r
    """

    conn = conn |> put_req_header("content-type", "message/rfc822") |> post(mail_path(ann), raw)
    assert %{"added" => %{"title" => "Call the plumber ✅"}} = json_response(conn, 200)
    [task] = inbox_tasks(ann)
    assert task.due_date == Date.add(Date.utc_today(), 1)
    assert note(task) == "The kitchen sink is leaking — call before noon."
  end

  test "a webhook's JSON (Postmark style) and a plain email without a subject", %{conn: conn} do
    ann = user!("ann")
    path = mail_path(ann)
    body = Jason.encode!(%{"Subject" => "Renew passport *", "TextBody" => "Expires in March."})
    assert json_response(conn |> put_req_header("content-type", "application/json") |> post(path, body), 200)

    raw = "From: me@example.com\nContent-Type: text/plain; charset=iso-8859-1\nContent-Transfer-Encoding: base64\n\n" <> Base.encode64(:unicode.characters_to_binary("Café receipts for taxes\nfrom last year", :utf8, :latin1))
    assert json_response(build_conn() |> put_req_header("content-type", "message/rfc822") |> post(path, raw), 200)

    tasks = inbox_tasks(ann)
    passport = Enum.find(tasks, &(&1.title == "Renew passport"))
    assert passport.starred and note(passport) == "Expires in March."
    cafe = Enum.find(tasks, &(&1.title == "Café receipts for taxes"))
    assert note(cafe) == "Café receipts for taxes\nfrom last year"
  end

  test "an email with NUL characters in it is a to-do without them", %{conn: conn} do
    ann = user!("ann")
    body = Jason.encode!(%{"Subject" => "Water\0 plants", "TextBody" => "Twice\0 a week."})
    assert json_response(conn |> put_req_header("content-type", "application/json") |> post(mail_path(ann), body), 200)
    assert [%{title: "Water plants"} = task] = inbox_tasks(ann)
    assert note(task) == "Twice a week."
  end

  test "an unknown or replaced secret is refused; calendar and MCP secrets don't work here", %{conn: conn} do
    ann = user!("ann")
    old = mail_path(ann)
    _new = mail_path(ann)
    assert json_response(post(conn, old, %{"subject" => "hi", "text" => ""}), 404)
    {:ok, %{url: cal}} = Wx.McpUrls.rotate_calendar(ann)
    secret = cal |> URI.parse() |> Map.get(:path) |> String.replace_prefix("/calendar/", "") |> String.replace_suffix(".ics", "")
    assert json_response(post(build_conn(), "/mail/#{secret}", %{"subject" => "hi"}), 404)
    assert inbox_tasks(ann) == []
  end
end
