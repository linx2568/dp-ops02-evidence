# DP-DEV-OPS-02 — Public Evidence Snapshot

This repository is a **public, sanitized delivery** of DP-DEV-OPS-02 for external main-brain review. The original local evidence remains unchanged at the local workspace; this snapshot only replaces local user paths and host identifiers with placeholders.

## Sanitization

- Local user profile: C:\Users\<user>
- Repository path: <repo>
- Python executable: <python.exe>
- Remote host: <vps>
- Runtime identifier: <runtime>

No access tokens, session keys, passwords, private configuration, production data, or full source repository are included. The test logs are local process evidence, not production venue data.

## Raw entry points

- [A–I report](https://raw.githubusercontent.com/linx2568/dp-ops02-evidence/delivery-final/DP-DEV-OPS-02-REPORT.md)
- [12-test summary](https://raw.githubusercontent.com/linx2568/dp-ops02-evidence/delivery-final/tests/test-summary.txt)
- [12-test results JSON](https://raw.githubusercontent.com/linx2568/dp-ops02-evidence/delivery-final/tests/test-results.json)
- [Evidence manifest](https://raw.githubusercontent.com/linx2568/dp-ops02-evidence/delivery-final/MANIFEST.csv)
- [Full evidence ZIP](https://raw.githubusercontent.com/linx2568/dp-ops02-evidence/delivery-final/evidence.zip)
- [SHA256SUMS](https://raw.githubusercontent.com/linx2568/dp-ops02-evidence/delivery-final/SHA256SUMS.txt)
- [AGENTS section](https://raw.githubusercontent.com/linx2568/dp-ops02-evidence/delivery-final/DP-DEV-OPS-02-agents-section.md)
- [Git status](https://raw.githubusercontent.com/linx2568/dp-ops02-evidence/delivery-final/DP-DEV-OPS-02-git-status.txt)
- [Tracked AGENTS diff](https://raw.githubusercontent.com/linx2568/dp-ops02-evidence/delivery-final/DP-DEV-OPS-02-git-diff.txt)

## Result

12 / 12 tests passed. The test logs include the 128 MiB hard-limit, 140 MiB over-limit, child-process inheritance, 85% soft-limit stop, suspended-start, Assign failure, user-Python isolation, preflight rejection, and Parquet batch cases.

The public copies have different SHA256 values from the original local files because local paths were replaced. SOURCE-HASHES.txt records the original local hashes; MANIFEST.csv records the public copies' hashes.

## Evidence levels

- DOC: report, AGENTS section, Git status/diff
- UNIT: test summary, test result JSON, JSONL logs, stdout/stderr, Parquet fixture

## Limitation

This is GitHub raw over a public repository. It is not a separate-network attestation. The files were fetched from aw.githubusercontent.com and checked for HTTP 200 and SHA256 equality on the publishing host.