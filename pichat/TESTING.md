# Running PiChat tests

Commands for each PiChat test suite. How to write tests is in
[TESTING_GUIDELINES.md](./TESTING_GUIDELINES.md). Run everything from the
repository root.

## Unit and integration

1. Run the unit suite:

   ```sh
   pichat/test/run-tests.sh
   ```

   ERT prints each test's time and a summary; any unexpected result exits
   nonzero.

2. Run the full suite, which adds real Pi RPC integration with the offline
   fake provider. It needs a working supported `pi` on `PATH`:

   ```sh
   pichat/test/run-tests.sh --full
   ```

   The summary includes RPC integration tests and no unexpected results.
   It also needs `jj` on `PATH`: one test checks Jobs workspaces against
   metadata the real jj writes, in a temporary repository with an empty
   jj configuration.

3. To also run the optional Consult, Embark, Evil and Orderless tests, add
   `--with-optional`. It uses this configuration's Elpaca builds and fails if
   one is missing. With it, only opt-in suites should appear as skipped.

For faster iteration on Linux, put fixtures on an executable tmpfs:

```sh
TMPDIR=/dev/shm pichat/test/run-tests.sh --full
```

tmpfs does not exercise disk persistence; keep a normal run for
storage-sensitive changes.

## SSH

Needs a disposable SSH target (a private loopback sshd with temporary keys
works) and the path of `pi` on it.

```sh
PICHAT_TEST_SSH_DIRECTORY=/ssh:HOST:/tmp/ \
PICHAT_TEST_SSH_PI=/PATH/TO/pi \
  timeout -s USR2 -k 10s 240s pichat/test/run-ssh-tests.sh
```

The command exits zero when ERT reports no unexpected results. Without a
second target, the independent-connection case is skipped.

- Set `PICHAT_TEST_SSH_PEER_DIRECTORY` to a writable TRAMP directory on a
  different SSH connection (a second loopback port works) to enable the
  independent-connection test.
- On timeout, `SIGUSR2` asks Emacs for a backtrace and `-k` stops it hard.
  Treat a watchdog exit as a failure, and check the fixture directory for
  leftover processes before removing it.

## Live UI

Live UI suites run in a separate Emacs with a private
`user-emacs-directory`. This wrapper runs one suite and writes the result to
`result.log` in that directory:

```sh
private=$(mktemp -d) || exit
trap 'rm -rf -- "$private"' EXIT
status=0
PI_OFFLINE=1 PI_SKIP_VERSION_CHECK=1 PI_TELEMETRY=0 \
PICHAT_UI_PRIVATE="$private/" \
  timeout -s USR2 -k 10s 600s emacs -Q -nw -L pichat -L pichat/test \
  --eval '(setq user-emacs-directory (getenv "PICHAT_UI_PRIVATE")
                use-dialog-box nil)' \
  -l SUITE \
  --eval '(let ((stats (ert-run-tests-batch SELECTOR)))
    (with-temp-file (expand-file-name "result.log" user-emacs-directory)
      (insert (with-current-buffer "*Messages*" (buffer-string))))
    (kill-emacs (if (> (ert-stats-completed-unexpected stats) 0) 1 0)))' \
  || status=$?
if [ -f "$private/result.log" ]; then
  cat "$private/result.log"
else
  printf '%s\n' 'No live UI test result was written' >&2
  if [ "$status" -eq 0 ]; then status=1; fi
fi
exit "$status"
```

| SUITE                            | SELECTOR                                                               | Needs                        |
|----------------------------------|------------------------------------------------------------------------|------------------------------|
| `pichat-test-jobs-live-ui`       | `'(and "^pichat-integration-jobs-live-ui-" (not "graphical-resize$"))` | terminal                     |
| `pichat-test-jobs-live-ui`       | `"^pichat-integration-jobs-live-ui-graphical-resize$"`                 | graphical Emacs (drop `-nw`) |
| `pichat-test-presets-live-ui`    | `"^pichat-integration-presets-live-ui-"`                               | terminal                     |
| `pichat-test-queue-live-ui`      | `"^pichat-integration-queue-live-ui-"`                                 | terminal                     |
| `pichat-test-request-live-ui`    | `"^pichat-integration-request-live-ui-"`                               | terminal                     |
| `pichat-test-ssh-reconfigure-ui` | `"^pichat-integration-ssh-reconfigure-live-ui$"`                       | the SSH variables above      |

- Without a terminal (for example from an agent), run the command under
  `script -q -e -c '...' terminal.log`.
- On Wayland, a graphical run may need `GDK_BACKEND=x11` with a working X
  display.
- The plan-phase Jobs scenario runs only with
  `PICHAT_TEST_PLANS_SKILL=/PATH/TO/plans`; it uses a temporary plan.
- The Jobs workspace and plans scenarios need `jj` on `PATH` and Linux
  `/proc`; they create temporary jj repositories with a private jj
  configuration. The plans scenario uses a test task adapter, not the
  plans skill; the configuration's own plan adapter has offline tests in
  `user/test/pichat-plan-loop-test.el` (command in that file).
- For an Evil run, add the Evil and goto-chg build directories to the load
  path and, before `-l SUITE`, add
  this argument:

  ```sh
  --eval '(progn
    (require (quote evil))
    (require (quote pichat-evil))
    (evil-mode 1)
    (pichat-evil-setup))'
  ```

A passing run exits zero and `result.log` shows the selected tests with no
unexpected results. Check that ERT ran the intended selector and account for
any skips.

## Mermaid with Docker

With Docker running and the configured image already pulled:

```sh
PICHAT_TEST_MERMAID_DOCKER=1 pichat/test/run-tests.sh
```

The tests never pull images.

## Coverage

Coverage uses Undercover on source files; the normal run stays the
authoritative check. Start this Emacs once so Elpaca installs `undercover`.

```sh
pichat/test/run-coverage.sh                  # per-file text report
pichat/test/run-coverage.sh --format lcov    # writes coverage/lcov.info
pichat/test/run-coverage-analysis.sh         # Markdown report in coverage/
pichat/test/run-test-overlap.sh              # per-test overlap, coverage/test-overlap/
```

- `--full` and `--with-optional` work as for `run-tests.sh`.
- `run-test-overlap.sh` also takes `--selector REGEXP`, `--output DIR`,
  `--report-only`, `--coupling` (static counts, no run) and
  `--diff DIR_A DIR_B`.
- Outside this configuration, set `PICHAT_COVERAGE_LOAD_PATH` to
  Undercover, `dash` and `shut-up` directories.
- `pichat-chat.el` is not instrumented, because Edebug misattributes its
  projection callbacks; percentages cover the instrumented files only.
- Compiled `pichat/*.elc` files make the run fail; delete them first.

## Benchmarks

Benchmarks print timings and never run under ERT.

```sh
emacs -Q --batch -L pichat -l pichat/test/benchmark-browsing.el
emacs -Q --batch -L pichat -l pichat/test/benchmark-rpc-buffering.el
emacs -Q --batch -L pichat -L /PATH/TO/markdown-mode \
  -l pichat/test/benchmark-transcript-preview.el
```

Each file's Commentary lists its settings, such as
`PICHAT_BENCHMARK_5X=1` and `PICHAT_BENCHMARK_SESSION=FILE` for the
transcript benchmark. Compare runs on the same Emacs build, input and GC
settings.

## Verify a new Pi release

[PI_COMPATIBILITY.md](./PI_COMPATIBILITY.md) records the releases that
passed and the upstream RPC changes already reviewed.

1. List upstream documentation changes since the last review:

   ```sh
   pichat/test/report-upstream-rpc-changes.sh
   ```

   It compares the recorded `last_reviewed_pi` with `pi --version`. Set
   `PI_UPSTREAM_DIR` to reuse a local Pi checkout.
2. Give every reported change a row in the compatibility ledger. Read the
   implementation diff when the documentation does not settle client
   impact.
3. Add or activate tests for behavior PiChat implements.
4. Run `pichat/test/run-tests.sh --full` against that release.
5. Record the result. Advance `last_verified_pi` only when the full suite
   passes, and `last_reviewed_pi` only when every change has a ledger row.
   Do not delete old ledger rows.
