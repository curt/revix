defmodule Revix.Workers.DeliveryResult do
  @moduledoc """
  Turns the result of sending an activity into the job's: a refusal that
  retrying can't change cancels the job, any other failure is retried.
  """

  # 408 and 429 are 4xx, but ask for another try.
  def to_job_result({:error, {:http_error, status} = reason})
      when status in 400..499 and status not in [408, 429],
      do: {:cancel, reason}

  def to_job_result(result), do: result
end
