defmodule Horde.MixProject do
  use Mix.Project

  @version "0.10.0"

  def project do
    [
      app: :horde,
      version: @version,
      elixir: "~> 1.7",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      docs: docs(),
      package: package(),
      name: "Horde",
      source_url: "https://github.com/elixir-horde/horde",
      aliases: [
        test: "test --no-start"
      ]
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      {:delta_crdt, "~> 0.6.2"},
      {:libring, "~> 1.7"},
      {:telemetry, "~> 1.0 or ~> 0.4.0"},
      {:telemetry_poller, "~> 1.0 or ~> 0.5.0"},
      {:ex_doc, "~> 0.16", only: :dev, runtime: false},
      {:benchee, "> 0.0.1", only: :dev, runtime: false},
      {:stream_data, "~> 0.4", only: :test},
      {:local_cluster, "~> 1.1", only: :test},
      {:schism, "~> 1.0.1", only: :test},
      {:dialyxir, "~> 1.4.3", only: [:dev, :test], runtime: false},
      {:test_app, path: "test_app", only: [:test]}
    ] ++ formal_deps()
  end

  defp formal_deps do
    if System.get_env("HORDE_FORMAL") == "1" do
      [{:lynx, "~> 0.2.0", only: :test, runtime: false}]
    else
      []
    end
  end

  defp package do
    [
      description: "Distributed supervisor & process registry built with DELTA-CRDTs",
      licenses: ["MIT"],
      maintainers: ["Derek Kraan", "Adriano Santos"],
      links: %{GitHub: "https://github.com/derekkraan/horde"}
    ]
  end

  defp docs do
    [main: "readme", extras: extras()]
  end

  defp extras do
    [
      "README.md",
      "CHANGELOG.md",
      "guides/getting_started.md",
      "guides/eventual_consistency.md",
      "guides/state_handoff.md",
      "guides/libcluster.md"
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]
end
