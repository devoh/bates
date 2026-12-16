defmodule Bates.Middleware.ShakapackerTest do
  use ExUnit.Case, async: true

  alias Bates.ProcessInvocation
  alias Bates.Middleware.Shakapacker

  @variables %{
    "SHAKAPACKER_DEV_SERVER_HOST" => "127.0.0.1",
    "SHAKAPACKER_DEV_SERVER_PORT" => "5000"
  }

  test "adds the dev server host and port to environment and exports" do
    invocation = %ProcessInvocation{
      environment: %{"FOO" => "bar"},
      exports: %{"BAZ" => "qux"},
      command: "bin/shakapacker-dev-server"
    }

    result = Shakapacker.apply(invocation, %{assigned_port: 5000})

    assert result.environment == Map.put(@variables, "FOO", "bar")
    assert result.exports == Map.put(@variables, "BAZ", "qux")
  end

  test "raises when the service has no assigned port" do
    invocation = %ProcessInvocation{command: "bin/shakapacker-dev-server"}

    assert_raise ArgumentError, ~r/requires a `port`/, fn ->
      Shakapacker.apply(invocation, %{assigned_port: nil})
    end
  end

  test "is registered under the name `shakapacker`" do
    assert Bates.Middleware.Registry.lookup("shakapacker") ==
             {:ok, Shakapacker}
  end
end
