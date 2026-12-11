# Summarizes self-hosted pool jobs for a GitHub Actions workflow run.
#
# Caller:
#   .github/actions/watch-pool-queue/watch.sh
#
# Input:
#   A JSON array produced by `gh api --paginate --slurp` against:
#     repos/{owner}/{repo}/actions/runs/{run_id}/jobs?per_page=100
#   Each array element is one API response page with a `.jobs` array.
#
# Arguments:
#   --arg pool_label <label>   Runner label to match case-insensitively.
#
# Output:
#   One tab-separated line:
#     <total_pool_jobs>\t<queued_pool_jobs>\t<oldest_queued_created_at>
#   When pool jobs are not queued, the third column is empty.

# Flatten every API response page into one list of job objects.
[ .[].jobs[] ] as $all_jobs

# Normalize the target runner label once before filtering.
| ($pool_label | ascii_downcase) as $target_label

# Keep only jobs with runner labels that include the target pool label.
| [
    $all_jobs[]
    | select(any(.labels[]?; ascii_downcase == $target_label))
  ] as $pool_jobs

# Keep only the pool jobs that are still waiting for a runner.
| [
    $pool_jobs[]
    | select(.status == "queued")
  ] as $queued_jobs

# Collect creation timestamps for queued pool jobs and pick the earliest one.
| [
    $queued_jobs[]
    | .created_at
  ] as $queued_timestamps
| ($queued_timestamps | sort) as $sorted_timestamps
| ($sorted_timestamps | first // "") as $oldest_queued

# Emit the counts and earliest timestamp in a single tab-separated row.
| ($pool_jobs | length) as $total_count
| ($queued_jobs | length) as $queued_count
| "\($total_count)\t\($queued_count)\t\($oldest_queued)"
