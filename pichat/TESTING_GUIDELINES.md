# PiChat testing guidelines

How to write PiChat tests. Tests are the behavior specification: a behavior
covered by a test is not described again in prose. How to run each suite is
in [TESTING.md](./TESTING.md).

## Principles

- Test behavior that users or the Pi integration depend on, through the
  most observable seam: buffer text, emitted events, RPC messages, stored
  records.
- Cross the Pi boundary with a real `pi --mode rpc` process and the
  deterministic fake provider. Never call real model APIs.
- Keep small Emacs-only unit tests for parsing, permission logic and pure
  rendering.
- Tests never touch the user's state: no network, API keys, user input, real
  Pi config, sessions, credentials, Jobs store or Transient history.
- A requested suite either runs or fails. Full mode without a working `pi`
  is a failure, not a skip.

## Suites

- **Unit** (default run): parsers, callback dispatch, approval policy, tool
  registry encoding, rendering and session fixtures.
- **Integration** (`--full`): a real Pi RPC process with the fake provider.
- **Opt-in**: SSH, live UI, Docker and coverage runs, each with its own
  requirements. They are never loaded by the default runner.

## Writing a test

A good test has:

- a name that states the behavior;
- minimal setup, through the shared support modules;
- assertions on observable state, events, RPC messages or visible text;
- bounded waits on events or state, with diagnostics on timeout, never
  `sleep-for`;
- separate waits for prompt acceptance and the later `agent_settled` event;
- cleanup in `unwind-protect` for processes, buffers, files, timers and
  handlers;
- reset of mutable PiChat globals: session registries, event handlers, tool
  registrations, approval state.

Avoid:

- snapshots of whole buffers when one behavior matters;
- assertions on private helpers (`pichat--…`) when an observable seam exists;
- stubbing persistence or disabling its synchronization to save time;
- wall-clock thresholds; timings belong in benchmarks.

## Fake provider and isolation

- Integration tests isolate Pi state with a temporary
  `PI_CODING_AGENT_DIR`, `PI_CODING_AGENT_SESSION_DIR`, project directory and
  session directory.
- Start Pi with every source of user state disabled:

  ```text
  pi --mode rpc --no-session --offline --no-approve --no-builtin-tools \
    --no-context-files --no-skills --no-prompt-templates --no-themes \
    --no-extensions -e pichat/test/fixtures/fake-provider.ts \
    --model pichat-fake/pichat-fake
  ```

  Session tests may drop `--no-session` and pass an isolated `--session-dir`.
  Bridge suites add `pichat/bridge/pichat-bridge.ts` with another `-e`;
  dialog and lifecycle scenarios may load `rpc-test-extension.ts`.
- A successful `get_state` is the readiness barrier. Then disable automatic
  retry and compaction over RPC, unless the test is about them.
- The fake provider consumes a per-test queue of scripted turns: text, tool,
  error and delayed responses. It validates expected context, honors
  `AbortSignal`, fails on unexpected model calls, and lets the test check
  every turn was used. Prompt matching is a convenience, not the scripting
  mechanism.
- A registered fake provider carries inert `baseUrl`, `apiKey` and `api`
  values, which Pi requires for custom models.

## Live UI and SSH tests

- Live UI tests run in a separate `emacs -Q`, terminal or graphical, with a
  private `user-emacs-directory`. Never in the user's Emacs and never through
  `emacsclient`.
- They check UI and runtime state programmatically. They are not visual
  review: a passing graphical test does not prove the layout was visible.
- SSH tests use a disposable target or a private loopback sshd with
  temporary keys and directories. They never read normal remote Pi state and
  never disrupt shared connections; network failure is tested offline.
- Bound every live or SSH run with an external `timeout`, because
  synchronous TRAMP setup can suspend Lisp timeouts.

## Shared support

Reusable mechanics live in support modules, not in another suite's file:

- `test/pichat-test-support.el`: runtimes, processes, RPC waits, files.
- `test/pichat-test-history-support.el`: tree builders, history buffers.
- `test/pichat-test-chat-support.el`: chat cleanup, live-event builders.
- `test/pichat-test-job-support.el`: Jobs fixtures.
- `test/pichat-test-real-ssh-support.el`: real-SSH setup and cleanup.

Support modules register no ERT tests. Scenario-specific layouts and
assertions stay in the suite.

## Unimplemented behavior

A test for wanted behavior that does not exist yet uses `ert-skip` with a
precise reason and keeps its assertions. It is activated in the change that
implements the behavior. Expected failures are not a permanent substitute.

## Coverage

Coverage and per-test overlap reports help find missing scenarios. They
never justify deleting a test on their own: a test whose forms all run
elsewhere may still be the only one asserting an outcome or injecting a
fault. Remove or merge a test only when another named test protects the
same behavior; where practical, break the behavior in a scratch copy and
watch the protector fail.

## Review checklist

1. Does the name state the behavior, and do the assertions check it through
   an observable seam?
2. Is all state temporary and isolated, with cleanup on failure?
3. Are waits bounded and event-based?
4. Does the change add prose that a test already specifies?
5. Is a new opt-in requirement written in `TESTING.md`?
