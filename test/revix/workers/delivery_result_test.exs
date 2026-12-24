defmodule Revix.Workers.DeliveryResultTest do
  use ExUnit.Case, async: true

  import Revix.Workers.DeliveryResult

  test "passes success through" do
    assert to_job_result(:ok) == :ok
  end

  test "cancels when the server refuses the activity" do
    for status <- [400, 401, 404, 410, 499] do
      assert to_job_result({:error, {:http_error, status}}) == {:cancel, {:http_error, status}}
    end
  end

  test "cancels when there is nobody to deliver to, or for" do
    for reason <- [:no_inbox, :blocked, :not_found] do
      assert to_job_result({:error, reason}) == {:cancel, reason}
    end
  end

  test "retries timeouts, throttling, server errors and everything else" do
    # An address that doesn't resolve counts as unsafe, but may come back.
    for reason <- [
          {:http_error, 399},
          {:http_error, 408},
          {:http_error, 429},
          {:http_error, 500},
          {:http_error, 503},
          :unsafe_url,
          %Req.TransportError{reason: :timeout}
        ] do
      assert to_job_result({:error, reason}) == {:error, reason}
    end
  end
end
