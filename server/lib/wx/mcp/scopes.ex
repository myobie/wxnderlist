defmodule Wx.MCP.Scopes do
  @moduledoc "Check the entire batch before performing the first write. New tools default to denied."
  @read ~w(open lists list tasks task search tags invitations activity work_queue inbox file chat trash)
  @write ~w(add_task update_task delete_task put_back add_item create_list comment write_page replace_in_page
           add_subtask update_subtask delete_subtask claim add_link delete_link attach_file delete_file
           update_comment delete_comment message update_message delete_message update_list delete_list create_folder)
  @sharing ~w(accept_invitation decline_invitation invite remove_member set_role)
  # Your own settings (Wx.MCP.Settings, "As me" only): reading them is Read, changing them is
  # Write, the person's "Read and write" choice on the consent page and in Settings ▸ Agents.
  @settings_read ~w(settings)
  @settings_write ~w(update_settings)

  def required(message, user \\ nil)

  def required(%{"method" => "tools/call", "params" => %{"name" => name} = p}, user) do
    args = p["arguments"] || %{}

    cond do
      name in @read or name in @settings_read ->
        ["wx:read"]

      name in @settings_write ->
        ["wx:write"]

      name in @sharing ->
        ["wx:share"]

      name == "create_list" and is_map(args) and Map.has_key?(args, "for") ->
        ["wx:write", "wx:share"]

      name == "update_list" and is_map(args) and Map.has_key?(args, "folder") ->
        # A private folder only changes this person's sidebar. move_list also
        # refuses to move a shared list directly into a private folder.
        if user && Enum.any?(Wx.Sync.Reads.private_folders(user), &(&1.id == args["folder"])) do
          ["wx:write"]
        else
          ["wx:write", "wx:share"]
        end

      name in @write ->
        ["wx:write"]

      true ->
        ["unsupported"]
    end
  end

  def required(_, _), do: ["wx:read"]
end
