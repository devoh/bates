defmodule Bates.App do
  use GenServer, restart: :transient
  require Logger

  alias Bates.{DependencyGraph, Middleware, ProcessInvocation, Service}

  @timeout 60_000
  @max_log_lines 1_000
  @crash_log_lines 20
  @poll_interval Application.compile_env(:bates, :poll_interval, 200)
  @readiness_timeout Application.compile_env(
                       :bates,
                       :readiness_timeout,
                       60_000
                     )
  # Seconds a service gets to exit after SIGTERM before erlexec sends SIGKILL.
  @stop_grace_period Application.compile_env(:bates, :stop_grace_period, 10)

  # Public API

  def start_link({name, _root, _services} = config) do
    GenServer.start_link(__MODULE__, config, name: via_tuple(name))
  end

  def child_spec({name, _root, _services} = config) do
    %{
      id: {__MODULE__, name},
      start: {__MODULE__, :start_link, [config]},
      restart: :transient
    }
  end

  def up(name) do
    GenServer.call(via_tuple(name), :up, @timeout)
  end

  def up(name, service_name) do
    GenServer.call(via_tuple(name), {:up, service_name}, @timeout)
  end

  def up_addons(name) do
    GenServer.call(via_tuple(name), :up_addons, @timeout)
  end

  def down(name) do
    GenServer.call(via_tuple(name), :down, @timeout)
  end

  def down(name, service_name) do
    GenServer.call(via_tuple(name), {:down, service_name}, @timeout)
  end

  def paused?(name) do
    GenServer.call(via_tuple(name), :paused?)
  end

  def status(name) do
    GenServer.call(via_tuple(name), :status)
  end

  @doc "Returns the application's root directory, expanded."
  def root(name) do
    GenServer.call(via_tuple(name), :root)
  end

  def snapshot(name) do
    GenServer.call(via_tuple(name), :snapshot)
  end

  def addon_snapshot(name) do
    GenServer.call(via_tuple(name), :addon_snapshot)
  end

  def service_status(name, service_name) do
    GenServer.call(via_tuple(name), {:service_status, service_name})
  end

  def services(name) do
    GenServer.call(via_tuple(name), :services)
  end

  @doc """
  Returns each service's buffered output as
  `{:ok, [%{name: name, lines: lines}]}`.

  Options: `:service` limits the result to one service (or returns
  `{:error, :unknown_service}`), and `:lines` keeps only the last N
  lines of each.
  """
  def logs(name, opts \\ []) do
    GenServer.call(via_tuple(name), {:logs, opts})
  end

  # Callbacks

  @impl GenServer
  def init({name, root, services}) do
    Process.flag(:trap_exit, true)

    service_states =
      Map.new(services, fn %Service{} = service ->
        {service.name,
         %{
           config: service,
           assigned_port: nil,
           pid: nil,
           ready: false,
           started_at: nil,
           exit_status: nil,
           exports: %{},
           log_buffer: :queue.new(),
           log_count: 0
         }}
      end)

    {:ok,
     %{
       name: name,
       root: root,
       services: service_states,
       graph:
         DependencyGraph.new(Map.new(services, &{&1.name, &1.depends_on})),
       pids: %{},
       pending: MapSet.new(),
       exports_broadcast: false,
       addons_broadcast: false,
       paused: false
     }}
  end

  @impl GenServer
  def handle_call(:up, _from, state) do
    state = %{state | paused: false}
    closure = MapSet.new(Map.keys(state.services))

    new_state =
      state
      |> request_start(closure)
      |> maybe_broadcast_addons_settled()
      |> maybe_broadcast_exports_settled()

    {:reply, :ok, new_state}
  end

  @impl GenServer
  def handle_call({:up, service_name}, _from, state) do
    case Map.get(state.services, service_name) do
      nil ->
        {:reply, {:error, :unknown_service}, state}

      _service_state ->
        state = %{state | paused: false}
        closure = DependencyGraph.requirements(state.graph, service_name)

        new_state =
          state
          |> request_start(closure)
          |> maybe_broadcast_addons_settled()
          |> maybe_broadcast_exports_settled()

        {:reply, :ok, new_state}
    end
  end

  @impl GenServer
  def handle_call(:up_addons, _from, state) do
    state = %{state | paused: false}
    closure = MapSet.new(addon_names(state))

    new_state =
      state
      |> request_start(closure)
      |> maybe_broadcast_addons_settled()

    {:reply, :ok, new_state}
  end

  @impl GenServer
  def handle_call(:snapshot, _from, state) do
    {:reply, build_snapshot(state), state}
  end

  @impl GenServer
  def handle_call(:addon_snapshot, _from, state) do
    {:reply, build_addon_snapshot(state), state}
  end

  @impl GenServer
  def handle_call(:down, _from, state) do
    # Waiting services go down first, so the stops broadcast an app that's
    # winding down rather than one still starting.
    state = %{state | pending: MapSet.new()}

    new_state =
      state.graph
      |> DependencyGraph.stop_order()
      |> Enum.reduce(state, fn service_name, acc ->
        service_state = Map.fetch!(acc.services, service_name)

        if service_state.pid != nil do
          stop_service(acc, service_name, service_state)
        else
          acc
        end
      end)

    new_state = %{
      new_state
      | exports_broadcast: false,
        addons_broadcast: false,
        paused: true
    }

    {:reply, :ok, new_state}
  end

  @impl GenServer
  def handle_call({:down, service_name}, _from, state) do
    case Map.get(state.services, service_name) do
      nil ->
        {:reply, {:error, :unknown_service}, state}

      _service_state ->
        closure = DependencyGraph.dependents(state.graph, service_name)

        ordered =
          state.graph
          |> DependencyGraph.stop_order()
          |> Enum.filter(&MapSet.member?(closure, &1))

        # As in `down/1`, waiting dependents go down before the stops.
        state = cancel_start(state, service_name)

        {new_state, stopped} =
          Enum.reduce(ordered, {state, []}, fn name, {acc, acc_stopped} ->
            svc = Map.fetch!(acc.services, name)

            if svc.pid != nil do
              {stop_service(acc, name, svc), [name | acc_stopped]}
            else
              {acc, acc_stopped}
            end
          end)

        stopped = Enum.reverse(stopped)

        cascaded =
          stopped
          |> Enum.reject(&(&1 == service_name))
          |> Enum.map(&%{service: &1, status: "down"})

        new_state = %{
          new_state
          | exports_broadcast: false,
            addons_broadcast: false,
            paused: true
        }

        {:reply, {:ok, cascaded}, new_state}
    end
  end

  @impl GenServer
  def handle_call(:paused?, _from, state) do
    {:reply, state.paused, state}
  end

  @impl GenServer
  def handle_call(:status, _from, state) do
    {:reply, derive_status(state), state}
  end

  @impl GenServer
  def handle_call({:service_status, service_name}, _from, state) do
    case Map.get(state.services, service_name) do
      nil -> {:reply, "unknown", state}
      service_state -> {:reply, status_of(state, service_state), state}
    end
  end

  @impl GenServer
  def handle_call(:services, _from, state) do
    service_list =
      Enum.map(state.services, fn {_name, svc} ->
        %{
          name: svc.config.name,
          hostname: svc.config.hostname,
          status: status_of(state, svc),
          port: svc.assigned_port,
          depends_on: svc.config.depends_on
        }
      end)

    {:reply, service_list, state}
  end

  @impl GenServer
  def handle_call(:root, _from, state) do
    {:reply, Path.expand(state.root), state}
  end

  @impl GenServer
  def handle_call({:logs, opts}, _from, state) do
    reply =
      with {:ok, services} <- select_services(state, opts[:service]) do
        {:ok,
         Enum.map(services, fn svc ->
           %{name: svc.config.name, lines: tail(svc.log_buffer, opts[:lines])}
         end)}
      end

    {:reply, reply, state}
  end

  @impl GenServer
  def handle_info({:check_ready, service_name}, state) do
    case Map.get(state.services, service_name) do
      %{pid: pid, ready: false, assigned_port: port} = svc
      when not is_nil(pid) ->
        case connect_loopback(port) do
          {:ok, socket} ->
            :gen_tcp.close(socket)
            new_svc = %{svc | ready: true}
            new_state = put_in(state, [:services, service_name], new_svc)
            broadcast_service(state.name, service_name, {:status, "up"})
            broadcast_app(state.name, {:status, derive_status(new_state)})

            new_state =
              new_state
              |> start_eligible()
              |> maybe_broadcast_addons_settled()
              |> maybe_broadcast_exports_settled()

            {:noreply, new_state}

          {:error, _} ->
            elapsed = System.monotonic_time(:millisecond) - svc.started_at

            if elapsed >= @readiness_timeout do
              :exec.stop(pid)
              new_pids = Map.delete(state.pids, pid)
              message = "Timed out waiting for port #{port}"

              new_svc = %{
                svc
                | pid: nil,
                  ready: false,
                  started_at: nil,
                  exit_status: :timeout,
                  exports: %{}
              }

              new_state = %{state | pids: new_pids}
              new_state = put_in(new_state, [:services, service_name], new_svc)
              new_state = cancel_start(new_state, service_name)

              broadcast_service(
                state.name,
                service_name,
                {:status, "crashed", message}
              )

              broadcast_app(state.name, {:status, derive_status(new_state)})

              new_state =
                new_state
                |> maybe_broadcast_addons_settled()
                |> maybe_broadcast_exports_settled()

              {:noreply, new_state}
            else
              Process.send_after(
                self(),
                {:check_ready, service_name},
                @poll_interval
              )

              {:noreply, state}
            end
        end

      _ ->
        {:noreply, state}
    end
  end

  @impl GenServer
  def handle_info({stream, os_pid, data}, state)
      when stream in [:stdout, :stderr] do
    case Map.get(state.pids, os_pid) do
      nil ->
        {:noreply, state}

      service_name ->
        # shortcut: a line split across two chunks is buffered as two
        # lines; carry the partial tail between chunks if that matters.
        lines =
          data
          |> String.trim_trailing()
          |> String.split("\n")
          |> Enum.map(&String.trim/1)

        Enum.each(lines, &log(state.name, service_name, &1))
        svc = Map.fetch!(state.services, service_name)
        new_svc = Enum.reduce(lines, svc, &buffer_log(&2, &1))

        new_state = put_in(state, [:services, service_name], new_svc)
        {:noreply, new_state}
    end
  end

  @impl GenServer
  def handle_info({:EXIT, exit_pid, reason}, state) do
    case Map.get(state.pids, exit_pid) do
      nil ->
        {:noreply, state}

      service_name ->
        svc = Map.fetch!(state.services, service_name)
        new_pids = Map.delete(state.pids, exit_pid)
        new_svc = %{svc | pid: nil, exports: %{}}

        {new_svc, broadcast_msg} =
          if svc.exit_status == :timeout do
            # Already handled in check_ready timeout
            {new_svc, nil}
          else
            exit_status = extract_exit_status(reason)

            if exit_status == :normal do
              {%{new_svc | exit_status: :normal}, {:status, "down"}}
            else
              new_svc = %{new_svc | exit_status: exit_status}
              log_output = drain_log_buffer(new_svc)
              {new_svc, {:status, "crashed", log_output}}
            end
          end

        new_state = %{state | pids: new_pids}
        new_state = put_in(new_state, [:services, service_name], new_svc)

        new_state =
          if finished?(new_svc),
            do: new_state,
            else: cancel_start(new_state, service_name)

        if broadcast_msg do
          broadcast_service(state.name, service_name, broadcast_msg)
          broadcast_app(state.name, {:status, derive_status(new_state)})
        end

        new_state =
          new_state
          |> maybe_broadcast_addons_settled()
          |> maybe_broadcast_exports_settled()

        {:noreply, new_state}
    end
  end

  # Helpers

  # `pending` holds the services asked to start that haven't been started
  # yet. Each leaves it as it starts, so one that exits isn't started
  # again until it's asked for again.
  defp request_start(state, service_names) do
    stopped =
      MapSet.filter(service_names, &(state.services[&1].pid == nil))

    new_state =
      start_eligible(%{state | pending: MapSet.union(state.pending, stopped)})

    # Starts broadcast for themselves; one left waiting needs announcing.
    if MapSet.size(new_state.pending) > 0,
      do: broadcast_app(state.name, {:status, derive_status(new_state)})

    new_state
  end

  # Forgets a service that stopped, and those waiting on it.
  defp cancel_start(state, service_name) do
    blocked = DependencyGraph.dependents(state.graph, service_name)
    %{state | pending: MapSet.difference(state.pending, blocked)}
  end

  # Dependencies go first, so a portless one that's up as soon as it
  # spawns lets its dependents start in the same pass.
  defp start_eligible(state) do
    state.graph
    |> DependencyGraph.stop_order()
    |> Enum.reverse()
    |> Enum.filter(&MapSet.member?(state.pending, &1))
    |> Enum.reduce(state, fn service_name, acc ->
      service_state = Map.fetch!(acc.services, service_name)

      if eligible_to_start?(service_state, acc) do
        start_service(
          %{acc | pending: MapSet.delete(acc.pending, service_name)},
          service_name,
          service_state
        )
      else
        acc
      end
    end)
  end

  defp eligible_to_start?(%{pid: pid}, _state) when not is_nil(pid),
    do: false

  defp eligible_to_start?(%{config: %Service{depends_on: depends_on}}, state) do
    Enum.all?(depends_on, fn name ->
      dependency = Map.fetch!(state.services, name)

      service_status_name(dependency) == "up" or
        (finished?(dependency) and not MapSet.member?(state.pending, name))
    end)
  end

  # A portless service that exited cleanly did its job, like a migration.
  defp finished?(%{exit_status: :normal, assigned_port: nil}), do: true
  defp finished?(_service_state), do: false

  defp start_service(state, service_name, service_state) do
    config = service_state.config

    assigned_port = assign_port(config)
    service_state = %{service_state | assigned_port: assigned_port}

    update_caddy_route(config.hostname, assigned_port)

    invocation = build_invocation(config, assigned_port, state)
    command = invocation |> ProcessInvocation.compile() |> to_charlist()
    root = state.root |> Path.expand() |> to_charlist()
    env = build_env(invocation.environment, state.name)

    # A service may be a wrapper that spawns the real server, so run it in
    # its own process group and stop the whole group with it.
    opts = [
      :stdout,
      :stderr,
      :kill_group,
      group: 0,
      kill_timeout: @stop_grace_period,
      cd: root,
      env: env
    ]

    # erlexec runs the kill command instead of sending `SIGTERM`, still
    # escalating to `SIGKILL` after the grace period.
    opts =
      if signal = invocation.stop_signal,
        do: [{:kill, ~c"kill -#{signal} $CHILD_PID"} | opts],
        else: opts

    case :exec.run_link(command, opts) do
      {:ok, pid, os_pid} ->
        new_svc = %{
          service_state
          | pid: pid,
            ready: false,
            exit_status: nil,
            exports: invocation.exports,
            log_buffer: :queue.new(),
            log_count: 0
        }

        new_pids = Map.put(state.pids, pid, service_name)
        # Also map the os_pid for stdout/stderr routing
        new_pids = Map.put(new_pids, os_pid, service_name)

        broadcast_service(state.name, service_name, {:status, "starting"})

        if assigned_port == nil do
          new_svc = %{new_svc | ready: true}
          new_state = %{state | pids: new_pids}
          new_state = put_in(new_state, [:services, service_name], new_svc)
          broadcast_service(state.name, service_name, {:status, "up"})
          broadcast_app(state.name, {:status, derive_status(new_state)})

          new_state
          |> maybe_broadcast_addons_settled()
          |> maybe_broadcast_exports_settled()
        else
          Process.send_after(
            self(),
            {:check_ready, service_name},
            @poll_interval
          )

          started_at = System.monotonic_time(:millisecond)
          new_svc = %{new_svc | started_at: started_at}
          new_state = %{state | pids: new_pids}
          new_state = put_in(new_state, [:services, service_name], new_svc)
          broadcast_app(state.name, {:status, derive_status(new_state)})

          new_state
          |> maybe_broadcast_addons_settled()
          |> maybe_broadcast_exports_settled()
        end

      {:error, reason} ->
        Logger.error(
          "Failed to start service #{service_name}: #{inspect(reason)}"
        )

        state
    end
  end

  defp stop_service(state, service_name, service_state) do
    pid = service_state.pid
    ref = Process.monitor(pid)
    :exec.stop(pid)

    receive do
      {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
    after
      (@stop_grace_period + 5) * 1_000 -> :ok
    end

    revert_caddy_route(service_state.config.hostname)

    new_svc = %{
      service_state
      | pid: nil,
        ready: false,
        started_at: nil,
        exit_status: nil,
        assigned_port: nil,
        exports: %{}
    }

    new_pids = Map.delete(state.pids, pid)
    new_state = %{state | pids: new_pids}
    new_state = put_in(new_state, [:services, service_name], new_svc)

    broadcast_service(state.name, service_name, {:status, "down"})
    broadcast_app(state.name, {:status, derive_status(new_state)})

    new_state
  end

  defp derive_status(state) do
    statuses =
      Enum.map(state.services, fn {_name, svc} -> status_of(state, svc) end)

    cond do
      Enum.all?(statuses, &(&1 == "up")) -> "up"
      Enum.all?(statuses, &(&1 == "down")) -> "down"
      Enum.any?(statuses, &(&1 == "crashed")) -> "crashed"
      Enum.all?(statuses, &(&1 in ["waiting", "starting", "up"])) -> "starting"
      true -> "partial"
    end
  end

  defp maybe_broadcast_exports_settled(state) do
    if not state.exports_broadcast and all_services_settled?(state) do
      exports = merge_exports(state)
      broadcast_app(state.name, {:exports_settled, exports})
      %{state | exports_broadcast: true}
    else
      state
    end
  end

  defp maybe_broadcast_addons_settled(state) do
    cond do
      state.addons_broadcast ->
        state

      addon_names(state) == [] ->
        # No addons in this app — there's nothing to settle. Mark the
        # gate so we don't keep re-evaluating, and broadcast the static
        # exports so callers waiting on the addon path can proceed.
        broadcast_app(
          state.name,
          {:addons_settled, merge_addon_exports(state)}
        )

        %{state | addons_broadcast: true}

      all_addons_settled?(state) ->
        broadcast_app(
          state.name,
          {:addons_settled, merge_addon_exports(state)}
        )

        %{state | addons_broadcast: true}

      true ->
        state
    end
  end

  defp all_services_settled?(state) do
    Enum.all?(state.services, fn {_name, svc} ->
      svc.pid != nil or svc.exit_status != nil
    end)
  end

  defp all_addons_settled?(state) do
    state
    |> addon_states()
    |> Enum.all?(fn svc ->
      # An addon is "settled" only once its dynamic exports are
      # trustworthy: either it became ready (the port is open and
      # `PGPORT` et al. point at a real listener) or it terminal-failed
      # (exports are gone but the caller deserves to hear why).
      # "Spawned but not yet ready" is not enough — `bates env` would
      # then hand the shell a port that isn't accepting connections.
      svc.exit_status != nil or (svc.pid != nil and svc.ready)
    end)
  end

  defp addon_names(state) do
    state.services
    |> Enum.filter(fn {_name, svc} -> svc.config.addon? end)
    |> Enum.map(fn {name, _svc} -> name end)
  end

  defp addon_states(state) do
    state.services
    |> Enum.filter(fn {_name, svc} -> svc.config.addon? end)
    |> Enum.map(fn {_name, svc} -> svc end)
  end

  defp merge_exports(state) do
    dynamic =
      Enum.reduce(state.services, %{}, fn {_name, svc}, acc ->
        Map.merge(acc, svc.exports)
      end)

    Map.merge(static_exports(state), dynamic)
  end

  defp merge_addon_exports(state) do
    dynamic =
      state
      |> addon_states()
      |> Enum.reduce(%{}, fn svc, acc -> Map.merge(acc, svc.exports) end)

    Map.merge(static_exports(state), dynamic)
  end

  defp static_exports(state) do
    Enum.reduce(state.services, %{}, fn {_name, svc}, acc ->
      context = %{
        service: svc.config,
        app_name: state.name,
        root: state.root,
        assigned_port: nil
      }

      modules =
        Enum.map(svc.config.middleware, &Bates.Middleware.Registry.lookup!/1)

      Map.merge(acc, Bates.Middleware.collect_static_exports(modules, context))
    end)
  end

  defp build_snapshot(state) do
    status = derive_status(state)
    services = Map.values(state.services)

    Map.merge(
      %{status: status, exports: merge_exports(state)},
      crash_details(status, services, "service")
    )
  end

  defp build_addon_snapshot(state) do
    status = derive_addon_status(state)
    addons = state.services |> Map.values() |> Enum.filter(& &1.config.addon?)

    Map.merge(
      %{status: status, exports: merge_addon_exports(state)},
      crash_details(status, addons, "addon")
    )
  end

  defp derive_addon_status(state) do
    statuses =
      state
      |> addon_states()
      |> Enum.map(&status_of(state, &1))

    cond do
      statuses == [] -> "up"
      Enum.all?(statuses, &(&1 == "up")) -> "up"
      Enum.all?(statuses, &(&1 == "down")) -> "down"
      Enum.any?(statuses, &(&1 == "crashed")) -> "crashed"
      Enum.all?(statuses, &(&1 in ["waiting", "starting", "up"])) -> "starting"
      true -> "partial"
    end
  end

  # Names the first crashed service (alphabetically) so the reason and
  # the log tail always describe the same one.
  defp crash_details("crashed", services, kind) do
    services
    |> Enum.sort_by(& &1.config.name)
    |> Enum.find(&(&1.exit_status not in [nil, :normal]))
    |> case do
      nil ->
        %{reason: nil, logs: nil}

      svc ->
        %{
          reason:
            "#{kind} #{svc.config.name} #{describe_exit(svc.exit_status)}",
          logs: %{
            service: svc.config.name,
            lines: tail(svc.log_buffer, @crash_log_lines)
          }
        }
    end
  end

  defp crash_details(_status, _services, _kind), do: %{reason: nil, logs: nil}

  defp describe_exit({:status, code}), do: "exited with status #{code}"
  defp describe_exit({:signal, signal}), do: "was killed by signal #{signal}"
  defp describe_exit(:timeout), do: "did not become ready in time"
  defp describe_exit(_), do: "crashed"

  # A service asked to start that's blocked on its dependencies is waiting.
  defp status_of(state, svc) do
    if MapSet.member?(state.pending, svc.config.name),
      do: "waiting",
      else: service_status_name(svc)
  end

  defp service_status_name(%{pid: pid, ready: true}) when not is_nil(pid),
    do: "up"

  defp service_status_name(%{pid: pid, ready: false}) when not is_nil(pid),
    do: "starting"

  defp service_status_name(%{exit_status: exit}) when exit in [:normal, nil],
    do: "down"

  defp service_status_name(_), do: "crashed"

  defp broadcast_service(app_name, service_name, message) do
    Phoenix.PubSub.broadcast(
      Bates.PubSub,
      "service:#{app_name}:#{service_name}",
      message
    )
  end

  defp broadcast_app(app_name, message) do
    Phoenix.PubSub.broadcast(Bates.PubSub, "app:#{app_name}", message)
  end

  defp buffer_log(%{log_buffer: buffer, log_count: count} = svc, message) do
    if count >= @max_log_lines do
      {_, trimmed} = :queue.out(buffer)
      %{svc | log_buffer: :queue.in(message, trimmed)}
    else
      %{svc | log_buffer: :queue.in(message, buffer), log_count: count + 1}
    end
  end

  defp select_services(state, nil), do: {:ok, Map.values(state.services)}

  defp select_services(state, service_name) do
    case Map.fetch(state.services, service_name) do
      {:ok, svc} -> {:ok, [svc]}
      :error -> {:error, :unknown_service}
    end
  end

  defp tail(buffer, nil), do: :queue.to_list(buffer)
  defp tail(buffer, lines), do: buffer |> :queue.to_list() |> Enum.take(-lines)

  defp drain_log_buffer(%{log_buffer: buffer}) do
    :queue.to_list(buffer) |> Enum.join("\n")
  end

  # Node binds `localhost` to whatever the resolver returns first, which on
  # macOS is `::1`, so a server like Vite listens on IPv6 loopback only.
  # Probe both families before declaring the service unreachable.
  defp connect_loopback(port) do
    case :gen_tcp.connect(~c"127.0.0.1", port, [], 100) do
      {:ok, socket} -> {:ok, socket}
      {:error, _} -> :gen_tcp.connect(~c"::1", port, [:inet6], 100)
    end
  end

  defp build_invocation(%Service{} = config, assigned_port, state) do
    validate_routable_middleware!(config)

    modules = Enum.map(config.middleware, &Middleware.Registry.lookup!/1)
    seed = seed_environment(config, state)
    initial = %ProcessInvocation{command: config.command, environment: seed}

    context = %{
      assigned_port: assigned_port,
      service: config,
      app_name: state.name,
      root: state.root
    }

    initial
    |> Middleware.apply_pipeline(modules, context)
    |> apply_user_environment(config)
  end

  defp apply_user_environment(%ProcessInvocation{} = invocation, %Service{
         name: name,
         environment: user_env
       }) do
    inherited = Map.merge(System.get_env(), scrub_path())

    resolved =
      Bates.Environment.apply(
        invocation.environment,
        user_env,
        name,
        inherited
      )

    %{invocation | environment: resolved}
  end

  defp seed_environment(%Service{name: name}, state) do
    requirements = DependencyGraph.requirements(state.graph, name)

    # Merge the deepest dependencies first so nearer ones win on conflict.
    state.graph
    |> DependencyGraph.stop_order()
    |> Enum.filter(&(&1 != name and MapSet.member?(requirements, &1)))
    |> Enum.reverse()
    |> Enum.reduce(%{}, fn dependency_name, acc ->
      Map.merge(acc, Map.fetch!(state.services, dependency_name).exports)
    end)
  end

  defp validate_routable_middleware!(%Service{hostname: nil}), do: :ok

  defp validate_routable_middleware!(%Service{
         name: name,
         middleware: middleware
       }) do
    if "port" in middleware do
      :ok
    else
      raise "Service #{inspect(name)} has a hostname but no \"port\" middleware. " <>
              "Add \"port\" to its middleware list."
    end
  end

  defp build_env(environment, app_name) do
    # `BATES_APP` lets `bates env <name>` detect that it's being invoked from
    # inside a service that bates already started for the same app, and
    # short-circuit instead of recursing into the daemon (which would deadlock
    # against the in-flight start).
    scrub_path()
    |> Map.put("BATES_APP", app_name)
    |> Map.merge(environment)
    |> Enum.map(fn {key, value} -> {to_charlist(key), to_charlist(value)} end)
  end

  # When `batesd` runs as a Mix release, the launcher prepends
  # `<release_root>/erts-*/bin` and `<release_root>/bin` to PATH so the daemon
  # finds its own `erl`. Children inherit that PATH, so a user service
  # running `elixir`/`mix` resolves `erl` to bates's release `erl` (which
  # computes `ROOTDIR` from its own location) and then fails to find
  # `<release_root>/bin/start.boot`. Strip those entries before handing PATH
  # to the child.
  defp scrub_path do
    with release_root when is_binary(release_root) <-
           System.get_env("RELEASE_ROOT"),
         path when is_binary(path) <- System.get_env("PATH") do
      scrubbed =
        path
        |> String.split(":", trim: true)
        |> Enum.reject(&path_inside_release?(&1, release_root))
        |> Enum.join(":")

      %{"PATH" => scrubbed}
    else
      _ -> %{}
    end
  end

  defp path_inside_release?(entry, release_root) do
    entry == Path.join(release_root, "bin") or
      String.starts_with?(entry, Path.join(release_root, "erts-"))
  end

  defp log(app_name, service_name, message) do
    prefix =
      if app_name == service_name do
        "[#{app_name}]"
      else
        "[#{app_name}:#{service_name}]"
      end

    Logger.info("#{prefix} #{message}")
  end

  defp assign_port(%Service{port: port}) when is_integer(port), do: port

  defp assign_port(%Service{port: :auto}), do: Bates.PortNumber.next()

  defp assign_port(%Service{hostname: hostname}) when not is_nil(hostname),
    do: Bates.PortNumber.next()

  defp assign_port(_service), do: nil

  defp update_caddy_route(nil, _port), do: :ok
  defp update_caddy_route(_hostname, nil), do: :ok

  defp update_caddy_route(hostname, port) do
    case Bates.Caddy.update_route(hostname, port) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "Failed to update Caddy route for #{hostname}: #{inspect(reason)}"
        )

        :ok
    end
  end

  defp revert_caddy_route(nil), do: :ok

  defp revert_caddy_route(hostname) do
    case Bates.Caddy.revert_route(hostname) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "Failed to revert Caddy route for #{hostname}: #{inspect(reason)}"
        )

        :ok
    end
  end

  defp extract_exit_status(:normal), do: :normal

  defp extract_exit_status({:exit_status, raw}) do
    case :exec.status(raw) do
      {:status, code} -> {:status, code}
      {:signal, signal, _core_dumped} -> {:signal, signal}
    end
  end

  defp extract_exit_status(_), do: :crashed

  defp via_tuple(name) when is_binary(name) do
    {:via, Registry, {Bates.ProcessRegistry, name}}
  end
end
