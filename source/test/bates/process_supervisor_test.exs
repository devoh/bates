defmodule Bates.ProcessSupervisorTest do
  # Suspends the shared registry's cleanup, so nothing else may run.
  use ExUnit.Case, async: false

  alias Bates.ProcessSupervisor

  test "app_names/0 leaves out an app that exited before the registry " <>
         "removed it" do
    test_pid = self()

    app =
      spawn(fn ->
        {:ok, _owner} = Registry.register(Bates.ProcessRegistry, "gone", nil)
        send(test_pid, :registered)
        receive do: (:stop -> :ok)
      end)

    assert_receive :registered

    # The partition removes an exited process's entries; holding it back
    # keeps "gone" registered after its process has died.
    partition = Module.concat(Bates.ProcessRegistry, "PIDPartition0")
    :sys.suspend(partition)

    try do
      ref = Process.monitor(app)
      send(app, :stop)
      assert_receive {:DOWN, ^ref, :process, ^app, _reason}

      refute "gone" in ProcessSupervisor.app_names()
    after
      :sys.resume(partition)
    end
  end
end
