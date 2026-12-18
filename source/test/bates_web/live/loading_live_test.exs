defmodule BatesWeb.LoadingLiveTest do
  use BatesWeb.ConnCase

  alias Bates.{App, Service}

  @server "elixir test/support/test_server.ex"

  defp start_app(db_command) do
    service = fn name, command, depends_on ->
      %Service{
        name: name,
        command: command,
        port: nil,
        hostname: "#{name}.myapp.test",
        middleware: ["port"],
        depends_on: depends_on
      }
    end

    services = [
      service.("db", db_command, []),
      service.("web", @server, ["db"])
    ]

    start_supervised!({App, {"myapp", ".", services}})
  end

  defp request_page(conn) do
    conn
    |> put_req_header("accept", "text/html")
    |> get("/loading/myapp/web")
  end

  defp has_status?(view, service, status) do
    has_element?(view, ".bates-loading__row", ~r/#{service}\s*: #{status}/)
  end

  test "shows each dependency's progress, then redirects", %{conn: conn} do
    start_app(@server)
    {:ok, view, _html} = conn |> request_page() |> live()

    assert has_status?(view, "db", "starting")
    assert has_status?(view, "web", "waiting")

    assert_eventually(fn -> has_status?(view, "db", "up") end)

    assert_push_event(
      view,
      "bates:replace-navigate",
      %{url: "https://web.myapp.test"},
      5_000
    )
  end

  test "names the dependency that crashed and shows its output",
       %{conn: conn} do
    start_app("sh -c 'sleep 0.5; echo boom; exit 1'")
    {:ok, view, html} = conn |> request_page() |> live()

    refute html =~ "crashed"

    assert_eventually(fn -> render(view) =~ "myapp crashed" end)
    assert render(view) =~ "service db exited with status 1"
    assert has_element?(view, ".bates-loading__detail", "boom")
  end

  test "shows a crash that happened before the page connected",
       %{conn: conn} do
    start_app("sh -c 'echo boom; exit 1'")
    conn = request_page(conn)
    assert_eventually(fn -> App.status("myapp") == "crashed" end)

    {:ok, view, html} = live(conn)

    assert html =~ "service db exited with status 1"
    assert has_element?(view, ".bates-loading__detail", "boom")
  end
end
