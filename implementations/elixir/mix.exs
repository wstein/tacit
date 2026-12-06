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
        links: %{
          "GitHub" => "https://github.com/wstein/tacit",
          "Specification" => "https://github.com/wstein/tacit/blob/main/spec/tacit-0.10.md"
        },
        files: ~w(lib priv mix.exs README.md LICENSE LICENSE-CC-BY-4.0)
      ],
      deps: [{:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false}],
      dialyzer: [plt_local_path: "_build", plt_core_path: "_build"]
    ]
  end
end
