# Test source and execution artifacts

Keep regression programs, intentional fixtures, runners and checkers in Git.
Nothing a run produces is kept: compiled kernels and probes, generated C,
firmware state, boot media, packet captures, screenshots, logs and build-input
inventories all live in a temporary state directory.

## No reports, no retained runs

Do not write test run reports. That covers Markdown write-ups of a run under
`tests/`, qualification and evidence summaries, receipts, checksum manifests,
and commits that record a run in docs or `roadmap.md`. Tell the user the
outcome, then commit the test, fixture or fix that the run exercised.

Give each run a fresh state directory under `~/.cache` or `~/.local/state/vinix`.
The Linux compatibility runner, for example, accepts `--state-dir DIR`. Delete
the directory when the run is finished. Keep it only while you are still
debugging a failure, and delete it once the failure is understood. Do not seal,
archive, inventory or checksum run output. Runs are cheap to repeat, and
retained output filled the development Mac's 1.8 TB disk.

Older tools in the tree (`evidence.v`, `qualify.v`, workspace archive, inventory
and receipt tools, and the Markdown reports they wrote) are historical. Their
state directories have been deleted, so they cannot be re-audited. Do not extend
them or add new ones.

## Git hooks

Enable the hooks in each clone:

```sh
git config core.hooksPath .githooks
v run tools/git-source-policy.v origin/master HEAD
```

The pre-commit hook refuses to add or change Markdown files under `tests/`
other than `README.md`. Deleting old reports is allowed.

The pre-push check examines all outgoing file versions, including files deleted
by later commits. It rejects generated result files, compiler-generated C in
result directories, result reports over 64 KiB, and any file over 5 MiB. Source
(`.v`, hand-written `.c`, `.h`, `.s`, `.sh`, `.diff`, `.patch`) is permitted.
Keep maintained test source outside result trees; deliberate fixtures belong
with the test that uses them. New remote refs exclude history in known
remote-tracking refs; with no known remote refs, the entire history is checked.

If an existing remote tip is missing locally, the hook fetches that exact object
from the push destination before checking. This leaves remote-tracking refs and
`FETCH_HEAD` unchanged. A failed fetch blocks the push.

Removing an artifact in a later commit does not remove it from a push. If it
has never been published, rewrite only the unpublished commits. Keep the
published base unchanged so the cleaned branch remains a fast-forward. Never
push `refs/vinix-backups/*`.
