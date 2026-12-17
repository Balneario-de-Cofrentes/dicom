defmodule Dicom.P10.ItemSequence do
  @moduledoc false

  # Measures undefined-length values that are kept as raw bytes, such as a
  # private sequence read as UN. The value ends at its own Sequence Delimitation
  # Item, so the nested structure has to be walked: the first delimiter in the
  # bytes can belong to an inner sequence or be part of a binary value.
  #
  # The content is Implicit VR Little Endian whatever the transfer syntax is
  # (PS3.5 Section 6.2.2). Some writers use Explicit VR instead, so that is
  # accepted too.

  alias Dicom.VR

  @item <<0xFE, 0xFF, 0x00, 0xE0>>
  @item_delim <<0xFE, 0xFF, 0x0D, 0xE0>>
  @seq_delim <<0xFE, 0xFF, 0xDD, 0xE0>>
  @delimiter_size 8

  @doc """
  Returns the size of the item sequence at the start of `binary`, without its
  closing delimiter.

  `:incomplete` means that the binary ends before the sequence does, and
  `:not_items` that the bytes are not a well-formed sequence of items.
  """
  @spec size(binary()) :: {:ok, non_neg_integer()} | :incomplete | :not_items
  def size(<<@item, _::binary>> = binary) do
    case {skip_items(binary, :implicit), skip_items(binary, :explicit)} do
      {{:ok, rest}, _} -> {:ok, size_before(binary, rest)}
      {_, {:ok, rest}} -> {:ok, size_before(binary, rest)}
      {:not_items, :not_items} -> :not_items
      _ -> :incomplete
    end
  end

  def size(_binary), do: :not_items

  # Bytes consumed up to `rest`, minus the closing delimiter
  defp size_before(binary, rest), do: byte_size(binary) - byte_size(rest) - @delimiter_size

  defp skip_items(binary, _vr_encoding) when byte_size(binary) < 8, do: :incomplete

  defp skip_items(<<@seq_delim, _length::32, rest::binary>>, _vr_encoding), do: {:ok, rest}

  defp skip_items(<<@item, 0xFFFFFFFF::32, rest::binary>>, vr_encoding) do
    with {:ok, rest} <- skip_elements(rest, vr_encoding), do: skip_items(rest, vr_encoding)
  end

  defp skip_items(<<@item, length::little-32, rest::binary>>, vr_encoding) do
    with {:ok, rest} <- skip_bytes(rest, length), do: skip_items(rest, vr_encoding)
  end

  defp skip_items(_binary, _vr_encoding), do: :not_items

  defp skip_elements(binary, _vr_encoding) when byte_size(binary) < 8, do: :incomplete

  defp skip_elements(<<@item_delim, _length::32, rest::binary>>, _vr_encoding), do: {:ok, rest}

  # The sequence delimiter also closes an item that lacks its own
  defp skip_elements(<<@seq_delim, _::binary>> = binary, _vr_encoding), do: {:ok, binary}

  defp skip_elements(<<@item, _::binary>>, _vr_encoding), do: :not_items

  defp skip_elements(<<_tag::32, rest::binary>>, vr_encoding) do
    with {:ok, length, content_encoding, rest} <- read_length(rest, vr_encoding),
         {:ok, rest} <- skip_value(rest, length, content_encoding) do
      skip_elements(rest, vr_encoding)
    end
  end

  defp skip_value(rest, 0xFFFFFFFF, vr_encoding), do: skip_items(rest, vr_encoding)
  defp skip_value(rest, length, _vr_encoding), do: skip_bytes(rest, length)

  defp read_length(<<length::little-32, rest::binary>>, :implicit) do
    {:ok, length, :implicit, rest}
  end

  defp read_length(<<vr_bytes::binary-size(2), rest::binary>>, :explicit) do
    case VR.from_binary(vr_bytes) do
      {:ok, vr} -> read_explicit_length(rest, vr, VR.long_length?(vr))
      {:error, :unknown_vr} -> :not_items
    end
  end

  defp read_explicit_length(<<_reserved::16, length::little-32, rest::binary>>, vr, true) do
    {:ok, length, if(vr == :UN, do: :implicit, else: :explicit), rest}
  end

  defp read_explicit_length(_binary, _vr, true), do: :incomplete

  defp read_explicit_length(<<length::little-16, rest::binary>>, _vr, false) do
    {:ok, length, :explicit, rest}
  end

  defp skip_bytes(binary, length) do
    case binary do
      <<_::binary-size(^length), rest::binary>> -> {:ok, rest}
      _ -> :incomplete
    end
  end
end
