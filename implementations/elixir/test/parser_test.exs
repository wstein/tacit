defmodule Tacit.ParserTest do
  use ExUnit.Case, async: true

  alias Tacit.{Lexer, Parser}
  alias Tacit.Parser.Node

  test "candidate rows retain physical order and put record-separating trivia between siblings" do
    source = "a\n  paragraph\n    # content\n  tail\n\n# separator\nb 2\n"
    %Parser.Document{nodes: nodes} = Parser.document(source)

    assert [
             %Node{line: %Lexer.Line{number: 1, text: "a"}, children: children},
             %Node{line: %Lexer.Line{number: 5, text: ""}},
             %Node{line: %Lexer.Line{number: 6, text: "# separator"}},
             %Node{line: %Lexer.Line{number: 7, text: "b 2"}},
             %Node{line: %Lexer.Line{number: 8, text: ""}}
           ] = nodes

    assert [
             %Node{line: %Lexer.Line{number: 2, indent: 2}},
             %Node{line: %Lexer.Line{number: 3, indent: 4, text: "# content"}},
             %Node{line: %Lexer.Line{number: 4, indent: 2}}
           ] = children

    assert Parser.lines(nodes) == Lexer.lines(source)
    assert [[first], [second]] = Parser.records(nodes, 0) |> Enum.to_list()
    assert first.line.number == 1
    assert second.line.number == 7
  end

  test "interior quotes do not relax bare assignment key restrictions" do
    assert {:error, %Tacit.Error{kind: :syntax, line: 1}} =
             Tacit.decode("a\"b:=1\nx 1")
  end
end
