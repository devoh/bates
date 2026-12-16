defmodule Bates.Middleware.Shakapacker do
  @behaviour Bates.Middleware

  alias Bates.ProcessInvocation

  @impl Bates.Middleware
  def apply(%ProcessInvocation{} = invocation, %{assigned_port: port})
      when is_integer(port) do
    variables = %{
      # Rails' proxy may resolve `localhost` to `::1`, where the dev server
      # isn't listening.
      "SHAKAPACKER_DEV_SERVER_HOST" => "127.0.0.1",
      "SHAKAPACKER_DEV_SERVER_PORT" => to_string(port)
    }

    %{
      invocation
      | environment: Map.merge(invocation.environment, variables),
        exports: Map.merge(invocation.exports, variables)
    }
  end

  def apply(%ProcessInvocation{}, _context) do
    raise ArgumentError,
          "the `shakapacker` middleware requires a `port` on its service"
  end
end
