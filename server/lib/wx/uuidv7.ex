defmodule Wx.UUIDv7 do
  @moduledoc """
  UUIDv7: 48-bit Unix millisecond timestamp, version 7, variant, random bits. The 12 bits after
  the version hold the time within the millisecond (RFC 9562, 6.2, method 3), so rows made one
  after the other sort in that order: history is read by id.

  Clients generate ids for what they create. The server generates them only
  for rows it creates itself (seeds, repeating to-dos, tokens).
  """

  @doc "Returns a new UUIDv7 as a lowercase hyphenated string."
  def generate(nanoseconds \\ System.system_time(:nanosecond)) do
    ms = div(nanoseconds, 1_000_000)
    within = div(rem(nanoseconds, 1_000_000) * 4096, 1_000_000)
    <<random::62, _::2>> = :crypto.strong_rand_bytes(8)
    Ecto.UUID.load!(<<ms::48, 7::4, within::12, 2::2, random::62>>)
  end

  @doc """
  The same id every time for `name` within `id`, with `id`'s time: for rows the server makes from
  a request that can come twice.
  """
  def derive(id, name) do
    {:ok, <<ms::48, _::bitstring>>} = Ecto.UUID.dump(id)
    <<a::12, b::62, _::bitstring>> = :crypto.hash(:sha256, [String.downcase(id), 0, name])
    Ecto.UUID.load!(<<ms::48, 7::4, a::12, 2::2, b::62>>)
  end

  @doc "The time in a UUIDv7 (its first 48 bits, milliseconds); the epoch for anything else."
  def timestamp(id) do
    case Ecto.UUID.dump(id) do
      {:ok, <<ms::48, 7::4, _::bitstring>>} -> DateTime.from_unix!(ms, :millisecond)
      _ -> ~U[1970-01-01 00:00:00.000Z]
    end
  end

  @doc "The lowest id later than `time` (to the millisecond): rows made after it have this id or a higher one."
  def after_time(%DateTime{} = time), do: Ecto.UUID.load!(<<DateTime.to_unix(time, :millisecond) + 1::48, 7::4, 0::12, 2::2, 0::62>>)

  @doc "True when the string is a well-formed UUID (any version)."
  # As text: Ecto takes any 16 bytes for one too, and the database then refuses it.
  def valid?(value) when is_binary(value) and byte_size(value) == 36, do: match?({:ok, _}, Ecto.UUID.cast(value))
  def valid?(_), do: false
end
