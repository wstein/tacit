defmodule Tacit.TyperDuplicateTest do
  use ExUnit.Case, async: true

  test "large objects retain entry order and report a late duplicate on its own line" do
    entries = Enum.map(1..20_000, &{"k#{&1}", "value"})
    source = Enum.map_join(entries, fn {key, value} -> "#{key} #{value}\n" end)

    {elapsed, decoded} = :timer.tc(fn -> Tacit.decode!(source) end)
    assert decoded == %Tacit.Object{entries: entries}
    assert elapsed < 2_000_000, "decoding took #{elapsed} microseconds"

    error = assert_raise Tacit.Error, fn -> Tacit.decode!(source <> "k1 duplicate\n") end
    assert error.kind == "syntax"
    assert error.line == 20_001
  end
end
