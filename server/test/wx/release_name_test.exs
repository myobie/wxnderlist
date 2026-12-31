defmodule Wx.ReleaseNameTest do
  @moduledoc "The address a release gives its node (rel/env.sh.eex): `rpc` has to reach it on any machine."
  use ExUnit.Case, async: true

  @names ~w(FLY_APP_NAME FLY_PRIVATE_IP FLY_IMAGE_REF RELEASE_DISTRIBUTION RELEASE_NODE)

  defp node_named(env) do
    env = Map.merge(Map.new(@names, &{&1, nil}), env)
    {out, 0} = System.cmd("sh", ["-c", ". ./rel/env.sh.eex; echo \"$RELEASE_DISTRIBUTION $RELEASE_NODE\""], env: env)
    String.trim(out)
  end

  test "a self-hosted server's doesn't depend on the machine's own name" do
    assert node_named(%{}) == "name wxnderlist@127.0.0.1"
  end

  test "one that's set is kept" do
    assert node_named(%{"RELEASE_DISTRIBUTION" => "name", "RELEASE_NODE" => "wx@10.0.0.2"}) == "name wx@10.0.0.2"
    assert node_named(%{"RELEASE_NODE" => "wx"}) == "wx"
  end

  test "on Fly it's the machine's private address" do
    fly = %{"FLY_APP_NAME" => "wx", "FLY_PRIVATE_IP" => "fdaa::2", "FLY_IMAGE_REF" => "registry/wx:deployment-1"}
    assert node_named(fly) == "name wx-1@fdaa::2"
  end

  test "a server's files, the temporary ones too, are only for the user it runs as" do
    mode = fn command ->
      {out, 0} = System.cmd("sh", ["-c", "umask 022; . rel/env.sh.eex; umask"], env: [{"RELEASE_COMMAND", command}])
      out |> String.trim() |> String.to_integer(8)
    end

    for command <- ~w(start start_iex daemon daemon_iex), do: assert(mode.(command) == 0o077)
    # The other commands can run as someone else (root, in the container).
    assert mode.("rpc") == 0o022
  end
end
