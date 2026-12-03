{_, 0} = System.cmd("epmd", ["-daemon"])
:ok = LocalCluster.start()

Application.ensure_all_started(:horde)

if System.get_env("HORDE_FORMAL") == "1" do
  {:ok, _} = Application.ensure_all_started(:lynx)
end

ExUnit.start(exclude: [:skip])
