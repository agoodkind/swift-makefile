# Per-worktree build lock

Two build commands in one checkout can modify the same SwiftPM build directory or Xcode DerivedData. An interrupted compilation can leave a partial index and make the [dead code check](../deadcode/overview.md) fail.

The engine uses an advisory file lock to serialize work that shares those directories. Git identifies the worktree root even when a command starts in a subdirectory. Outside a Git checkout, the engine uses the working directory. The lock file stays outside DerivedData when a coverage build clears its intermediates.

## Nested commands

A nested operation in the current process reuses the lock. A child process can also reuse it when the inherited marker identifies the current worktree and a process that still exists. For example, a project command can call the engine again to compile a helper without waiting for its own parent.

## Waiting and failures

An independent build in the worktree waits for the lock. Builds in separate worktrees use separate locks and can proceed in parallel. The operating system releases the lock when the last process with an open copy of its file descriptor closes it or exits.

The lock coordinates commands that use the engine. It cannot prevent a separate compiler invocation from modifying the build directory. If the engine cannot open or acquire the lock, it reports the failure and continues without serialization.
