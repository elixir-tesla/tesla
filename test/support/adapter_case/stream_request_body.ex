defmodule Tesla.AdapterCase.StreamRequestBody do
  defmacro __using__(_) do
    quote do
      alias Tesla.AdapterCase.Echo
      alias Tesla.Env

      describe "Stream Request" do
        test "stream request body: Stream.map" do
          assert_streamed_body_arrives_intact(Stream.map(1..5, &to_string/1))
        end

        test "stream request body: Stream.unfold" do
          body =
            Stream.unfold(5, fn
              0 -> nil
              n -> {n, n - 1}
            end)
            |> Stream.map(&to_string/1)

          assert_streamed_body_arrives_intact(body)
        end

        test "stream request body: bare enumerable function of Stream.unfold" do
          body =
            Stream.unfold(5, fn
              0 -> nil
              n -> {to_string(n), n - 1}
            end)

          assert is_function(body, 2)
          assert_streamed_body_arrives_intact(body)
        end

        test "stream request body: bare enumerable function of Stream.resource" do
          test_pid = self()

          body =
            Stream.resource(
              fn -> 1 end,
              fn
                4 -> {:halt, 4}
                n -> {[to_string(n)], n + 1}
              end,
              fn _acc -> send(test_pid, :stream_closed) end
            )

          assert is_function(body, 2)
          assert_streamed_body_arrives_intact(body)
          assert_received :stream_closed
        end

        test "stream request body: Stream.take" do
          assert_streamed_body_arrives_intact(1..9 |> Stream.map(&to_string/1) |> Stream.take(5))
        end

        test "stream request body: Stream.take of the whole stream" do
          assert_streamed_body_arrives_intact(1..5 |> Stream.map(&to_string/1) |> Stream.take(5))
        end

        test "stream request body: Stream.take of nothing" do
          assert_streamed_body_arrives_intact(1..9 |> Stream.map(&to_string/1) |> Stream.take(0))
        end

        test "stream request body: Stream.take_while that matches nothing" do
          body = 1..9 |> Stream.map(&to_string/1) |> Stream.take_while(fn _ -> false end)

          assert_streamed_body_arrives_intact(body)
        end
      end

      defp assert_streamed_body_arrives_intact(body) do
        request = %Env{
          method: :post,
          url: "#{@http}/post",
          headers: [{"content-type", "text/plain"}],
          body: body
        }

        assert {:ok, %Env{} = response} = call(request)
        assert response.status == 200
        assert Echo.request_body(response.body) == Enum.join(body)
      end
    end
  end
end
