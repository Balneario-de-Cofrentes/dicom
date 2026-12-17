defmodule Dicom.P10.UndefinedLengthTest do
  @moduledoc """
  Undefined-length values kept as raw bytes (PS3.5 Sections 6.2.2 and 7.5).

  Every case runs through the reader and through the streaming parser, from
  memory and from a file with a read-ahead smaller than an element header.
  """
  use ExUnit.Case, async: true

  import Dicom.TestHelpers,
    only: [
      pad_to_even: 1,
      elem_explicit: 3,
      elem_implicit: 2,
      build_group_length_element: 1
    ]

  alias Dicom.DataSet

  @moduletag :tmp_dir

  @implicit "1.2.840.10008.1.2"
  @explicit "1.2.840.10008.1.2.1"

  @undefined <<0xFFFFFFFF::32>>
  @item <<0xFE, 0xFF, 0x00, 0xE0>>
  @item_delim <<0xFE, 0xFF, 0x0D, 0xE0, 0::32>>
  @seq_delim <<0xFE, 0xFF, 0xDD, 0xE0, 0::32>>

  @private_tag {0x0009, 0x1010}
  @private_header_implicit <<0x09, 0x00, 0x10, 0x10, @undefined::binary>>
  @private_header_explicit <<0x09, 0x00, 0x10, 0x10, "UN", 0::16, @undefined::binary>>
  # PurposeOfReferenceCodeSequence (0040,A170)
  @nested_implicit <<0x40, 0x00, 0x70, 0xA1, @undefined::binary>>
  @nested_explicit <<0x40, 0x00, 0x70, 0xA1, "SQ", 0::16, @undefined::binary>>

  describe "nested undefined-length sequences" do
    test "private sequence in implicit VR", context do
      assert_raw_value(context, @implicit, @private_header_implicit, nested_value())
    end

    test "UN in explicit VR holds implicit VR content", context do
      assert_raw_value(context, @explicit, @private_header_explicit, nested_value())
    end

    test "UN in explicit VR holding explicit VR content", context do
      code = elem_explicit({0x0008, 0x0100}, :SH, "113100")
      blob = elem_explicit({0x0009, 0x1011}, :OB, <<1, 2, 3, 4>>)

      un =
        <<0x09, 0x00, 0x12, 0x10, "UN", 0::16, @undefined::binary>> <>
          open_item(elem_implicit({0x0008, 0x0100}, "113100")) <> @seq_delim

      value = open_item(code <> @nested_explicit <> open_item(code) <> @seq_delim <> un <> blob)
      assert_raw_value(context, @explicit, @private_header_explicit, value)
    end

    test "inside an item of a known sequence", context do
      # DeidentificationMethodCodeSequence (0012,0064)
      sq =
        <<0x12, 0x00, 0x64, 0x00, @undefined::binary>> <>
          open_item(@private_header_implicit <> nested_value() <> @seq_delim) <> @seq_delim

      for {parser, result} <- parse_all(context, @implicit, sq <> trailing(@implicit)) do
        assert {:ok, ds} = result, "#{parser} failed"
        assert [item] = DataSet.get(ds, {0x0012, 0x0064})
        assert item[@private_tag].value == nested_value()
        assert Map.keys(item) == [@private_tag]
        assert DataSet.get(ds, {0x0020, 0x0010}) == "STUDY1"
      end
    end
  end

  describe "delimiter bytes that are not delimiters" do
    test "inside a defined-length element", context do
      value = open_item(elem_implicit({0x0009, 0x1011}, "AB" <> @seq_delim <> "CD"))
      assert_raw_value(context, @implicit, @private_header_implicit, value)
    end

    test "inside a defined-length item", context do
      content = elem_implicit({0x0009, 0x1011}, "AB" <> @seq_delim <> "CD")
      value = @item <> <<byte_size(content)::little-32>> <> content
      assert_raw_value(context, @implicit, @private_header_implicit, value)
    end
  end

  describe "lenient values" do
    test "empty value", context do
      assert_raw_value(context, @implicit, @private_header_implicit, <<>>)
    end

    test "bytes that are not items run to the first delimiter", context do
      assert_raw_value(context, @implicit, @private_header_implicit, "MYSTERY_DATA1234")
    end

    test "an item sequence that turns into something else runs to the first delimiter", context do
      value = open_item(elem_implicit({0x0008, 0x0100}, "113100")) <> "MYSTERY_DATA"
      assert_raw_value(context, @implicit, @private_header_implicit, value)
    end

    test "a stray item tag between elements runs to the first delimiter", context do
      value = @item <> @undefined <> @item <> <<4::little-32, "ABCD">>
      assert_raw_value(context, @implicit, @private_header_implicit, value)
    end

    test "an item closed by the sequence delimiter", context do
      value = @item <> @undefined <> elem_implicit({0x0008, 0x0100}, "113100")
      assert_raw_value(context, @implicit, @private_header_implicit, value)
    end
  end

  describe "truncated values" do
    test "every cut of a nested value is an error, never a shorter value", context do
      value = nested_value() <> @seq_delim

      for {ts, header} <- [
            {@implicit, @private_header_implicit},
            {@explicit, @private_header_explicit}
          ],
          size <- 0..(byte_size(value) - 1),
          data = header <> binary_part(value, 0, size),
          {parser, result} <- parse_all(context, ts, data) do
        assert result == {:error, :unexpected_end}, "#{parser}, #{ts}, #{size} bytes"
      end
    end
  end

  test "values larger than the read-ahead are read whole", context do
    blob = elem_implicit({0x0009, 0x1011}, :binary.copy(<<0xFE, 0xFF>>, 100_000))
    value = open_item(blob <> nested_value_sequence()) <> open_item(blob)
    assert_raw_value(context, @implicit, @private_header_implicit, value)
  end

  describe "delimiters of known sequences" do
    setup do
      # DeidentificationMethodCodeSequence (0012,0064)
      outer = <<0x12, 0x00, 0x64, 0x00, @undefined::binary>>
      %{sequence: outer <> nested_value() <> @seq_delim}
    end

    test "can fall on any read-ahead boundary", %{tmp_dir: tmp_dir, sequence: sequence} do
      data = sequence <> trailing(@implicit)
      path = write_p10(tmp_dir, p10(@implicit, data))
      {:ok, expected} = Dicom.parse_file(path)

      for read_ahead <- 1..byte_size(File.read!(path)) do
        events = Dicom.stream_parse_file(path, read_ahead: read_ahead)
        assert {:ok, ^expected} = Dicom.P10.Stream.to_data_set(events), "read-ahead #{read_ahead}"
      end
    end

    test "are an error when cut in half", %{sequence: sequence} = context do
      for {tag, _size} = match <- :binary.matches(sequence, [@item_delim, @seq_delim]),
          cut <- 4..7,
          data = binary_part(sequence, 0, tag + cut),
          {parser, result} <- parse_all(context, @implicit, data),
          # The reader takes a sequence cut inside its own delimiter as complete
          not (parser == :reader and binary_part(sequence, tag, 8) == @seq_delim) do
        assert result == {:error, :unexpected_end}, "#{parser}, #{inspect(match)}, #{cut} bytes"
      end
    end

    test "never raise, whatever the cut", %{sequence: sequence} = context do
      for size <- 0..byte_size(sequence),
          {parser, result} <- parse_all(context, @implicit, binary_part(sequence, 0, size)) do
        assert match?({:ok, _}, result) or result == {:error, :unexpected_end},
               "#{parser}, #{size} bytes: #{inspect(result)}"
      end
    end
  end

  defp nested_value, do: open_item(nested_value_sequence())

  defp nested_value_sequence do
    @nested_implicit <> open_item(elem_implicit({0x0008, 0x0100}, "113100")) <> @seq_delim
  end

  defp open_item(content), do: @item <> @undefined <> content <> @item_delim

  defp trailing(@implicit), do: elem_implicit({0x0020, 0x0010}, "STUDY1")
  defp trailing(@explicit), do: elem_explicit({0x0020, 0x0010}, :SH, "STUDY1")

  defp assert_raw_value(context, ts, header, value) do
    data = header <> value <> @seq_delim <> trailing(ts)

    for {parser, result} <- parse_all(context, ts, data) do
      assert {:ok, ds} = result, "#{parser} failed"
      assert %{vr: :UN, value: ^value} = DataSet.get_element(ds, @private_tag)
      assert DataSet.get(ds, {0x0020, 0x0010}) == "STUDY1"
      assert map_size(ds.elements) == 2, "#{parser} left stray elements"
    end
  end

  defp parse_all(%{tmp_dir: tmp_dir}, ts, data) do
    binary = p10(ts, data)
    path = write_p10(tmp_dir, binary)

    [
      reader: Dicom.parse(binary),
      stream: binary |> Dicom.stream_parse() |> Dicom.P10.Stream.to_data_set(),
      file_stream:
        path |> Dicom.stream_parse_file(read_ahead: 3) |> Dicom.P10.Stream.to_data_set()
    ]
  end

  defp p10(ts, data) do
    ts_elem = elem_explicit({0x0002, 0x0010}, :UI, pad_to_even(ts))
    <<0::1024, "DICM">> <> build_group_length_element(ts_elem) <> ts_elem <> data
  end

  defp write_p10(tmp_dir, binary) do
    path = Path.join(tmp_dir, "undefined_length.dcm")
    File.write!(path, binary)
    path
  end
end
