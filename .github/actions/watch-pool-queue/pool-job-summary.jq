[
  .[].jobs[]
  | select(any(.labels[]?; ascii_downcase == ($pool_label | ascii_downcase)))
]
| {
    total: length,
    queued: ([.[] | select(.status == "queued")] | length),
    oldest_queued: (
      [.[] | select(.status == "queued") | .created_at]
      | sort
      | first // ""
    )
  }
| "\(.total)\t\(.queued)\t\(.oldest_queued)"
