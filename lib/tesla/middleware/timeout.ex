defmodule Tesla.Middleware.Timeout do
  @moduledoc """
  Limits how long the caller waits for the downstream middleware and adapter.

  This middleware runs the remaining stack in a task. If the wait expires,
  it stops the task and returns `{:error, :timeout}`. This can happen even
  after the adapter has returned a response, for example during decoding.

  The adapter can also time out earlier. Increasing `:timeout` leaves
  transport settings such as Hackney's `:recv_timeout` unchanged.

  ## Examples

  ```elixir
  Tesla.client([{Tesla.Middleware.Timeout, timeout: 2_000}])
  ```

  To propagate OpenTelemetry context into the task, set `:task_module`
  to `OpentelemetryProcessPropagator.Task`.

  ```elixir
  defmodule MyClient do
    def client do
      Tesla.client([
        {Tesla.Middleware.Timeout, [
          timeout: 2_000,
          task_module: OpentelemetryProcessPropagator.Task
        }
      ])
    end
  end
  ```

  ## Options

  - `:timeout` - how long to wait in milliseconds (default `1000`), or `:infinity`.
  - `:task_module` - the `Task` module used to spawn tasks. Useful when you want
    to use alternatives such as `OpentelemetryProcessPropagator.Task` from the OTEL
    project.
  """

  @behaviour Tesla.Middleware

  @default_timeout 1_000

  @impl Tesla.Middleware
  def call(env, next, opts) do
    opts = opts || []
    timeout = Keyword.get(opts, :timeout, @default_timeout)
    task_module = Keyword.get(opts, :task_module, Task)
    env = put_gun_stream_owner(env, self())

    task = safe_async(task_module, fn -> Tesla.run(env, next) end)

    try do
      task
      |> task_module.await(timeout)
      |> repass_error
    catch
      :exit, {:timeout, _} ->
        task_module.shutdown(task, 0)
        {:error, :timeout}
    end
  end

  defp safe_async(task_module, func) do
    task_module.async(fn ->
      try do
        {:ok, func.()}
      rescue
        e in _ ->
          {:exception, e, __STACKTRACE__}
      catch
        type, value ->
          {type, value}
      end
    end)
  end

  defp put_gun_stream_owner(env, stream_owner),
    do: %{env | private: Map.put_new(env.private, :tesla_gun_stream_owner, stream_owner)}

  defp repass_error({:exception, error, stacktrace}), do: reraise(error, stacktrace)

  defp repass_error({:throw, value}), do: throw(value)

  defp repass_error({:exit, value}), do: exit(value)

  defp repass_error({:ok, result}), do: result
end
