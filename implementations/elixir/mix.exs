defmodule Tacit.MixProject do
  use Mix.Project

  def project do
    [
      app: :tacit,
      version: "0.1.0",
      elixir: "~> 1.18",
      description: "Lossless Tacit codec and formatter for Elixir.",
      package: [
        licenses: ["MIT", "CC-BY-4.0", "Unicode-3.0"],
        links: %{"GitHub" => "https://github.com/wstein/tacit"},
        files: ~w(lib priv mix.exs README.md LICENSE LICENSE-CC-BY-4.0)
      ],
      deps: []
    ]
  end
end
