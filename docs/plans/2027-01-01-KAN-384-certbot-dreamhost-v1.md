# Certbot DreamHost hooks → DreamHost v1 API

## Context

DreamHost switched off its legacy API (`https://api.dreamhost.com/?key=…&cmd=dns-add_record`)
on 2026-11-22. Its replacement, the v1 REST API, went live on 2026-11-25. Legacy keys return
401 on v1. A new v1 key has been issued and saved on the box, but
`scripts/server/certbot-dreamhost-auth.sh` and `certbot-dreamhost-cleanup.sh` still call the
legacy endpoint. So every DNS-01 renewal fails. certbot retries twice a day, so nothing expires
before its real date. Those dates are:

- uat-office.morrissheetmetal.co.nz: 26 Jan (UAT)
- *.docketworks.site and docketworks.site: 9 Feb
- office.morrissheetmetal.co.nz: 14 Feb (prod)

Goal: deployed by about 25 Jan, with `certbot renew --dry-run` green on every box.

Research sources: the merged acme.sh v1 plugin (acme.sh PR #7459), acme.sh issue #7549 and
dns-lexicon PR #132. I could not read DreamHost's own spec at developers.dreamhost.com
because the page is client-rendered. So the smoke test in step 1 is the proof, not the docs.

## Wire format (from acme.sh's merged code; step 1 confirms it)

- Auth: `Authorization: Bearer <key>`, `Accept: application/json`, `Content-Type: application/json`.
- Add: `POST https://api.dreamhost.com/v1/dns/{zone}` with
  `{"records":[{"name":"<name relative to zone>","type":"TXT","fields":{"content":"<value>"}}]}`.
  A response of 400 containing `"code":"duplicate"` counts as success.
- Remove: `DELETE https://api.dreamhost.com/v1/dns/{zone}` with
  `{"record":{"name":"<rel>","type":"TXT","value":"<value>"}}`. A 404 counts as success.
- Finding the zone: walk `CERTBOT_DOMAIN` up one label at a time. The first candidate for
  which `GET /v1/dns/{cand}?name=@&type=NS` returns 2xx is the zone. The record name is
  `_acme-challenge.<CERTBOT_DOMAIN>` with `.<zone>` removed from the end.

## Changes

1. **`scripts/server/certbot-dreamhost-auth.sh` / `-cleanup.sh`**: rewrite the curl calls to
   the format above. Keep everything else: how the key is resolved (env var, then
   `/etc/letsencrypt/dreamhost-api-key.txt`), auth exiting non-zero on failure, and cleanup
   warning without failing.
   - Fail on the HTTP status (`-w '%{http_code}'`), not by grepping for "success". Print the
     response body on failure.
   - The key goes in through `-H @-` on stdin, never in argv. The curl lines are being
     rewritten anyway, and re-typing the KAN-337 leak (key visible in `/proc/*/cmdline`) into
     new code would be a regression by choice. This closes the certbot half of KAN-337. The
     `instance.sh` renderer half stays on the backlog.
   - Changed after writing (ADR 0039): key lookup, the request helper and the zone walk came
     to about 40 lines, so they live once, in `scripts/server/certbot-dreamhost-api.sh`, which
     both hooks source. `server-setup.sh` installs it beside them, and `deploy.sh` hashes it.
   - Step 1 measured 206 s to 519 s per nameserver, and each of ns1-ns3 updates separately.
     So the fixed `sleep 120` is replaced by a poll of all three, with a 30-minute ceiling.
     `dnsutils` is added to the server-setup packages for `dig`.
2. **Key wording**: change the hint in `server-setup.sh` USAGE and `scripts/server/README.md`
   (currently "grant dns-* permissions") to a v1 key with **DNS Full Access**
   (`dns:read` + `dns:write`). Change the same hint in `docs/server_setup.md` if it has one.
3. **Rollout needs no new mechanism**: `deploy.sh` already hashes both hooks into
   `SERVER_SETUP_INPUTS`, so the next deploy re-runs `server-setup.sh`, which copies them to
   `/opt/docketworks/certbot-hooks/`.
4. **`docs/rewrite-history.md`**: one entry recording the API switch and the KAN-337 hooks
   ruling. Remove the "same defect in the certbot DNS hooks" clause from the KAN-337 line in
   `docs/rewrite-status.md`, since the backlog only shrinks.

## Worked examples (confirm these)

- `*.docketworks.site` + apex: certbot calls auth twice, both times with
  `CERTBOT_DOMAIN=docketworks.site`, giving zone `docketworks.site`, name `_acme-challenge`,
  and **two different values under the same name**. The second POST must not come back as
  `duplicate`. Step 1 tests exactly this.
- `office.morrissheetmetal.co.nz`: the walk tries `office.morrissheetmetal.co.nz` (not a zone)
  and then `morrissheetmetal.co.nz`, which is the zone. The name is `_acme-challenge.office`.
- Edge case, a legacy or bad key: the API returns 401, auth exits 1 and prints the body, and
  certbot logs the failure and retries at the next timer. Cleanup of a record that is already
  gone gets a 404, which is treated as OK.

## Branch

1. On `chore/snadly-repository`, commit exactly the **staged** set (the Python/Node toolchain
   bump: `.pre-commit-config.yaml`, `.python-version`, `pyproject.toml`, `uv.lock`, the
   `frontend/` package files, `.nvmrc`, `vite.config.ts`, `scripts/ops/sweep_dependencies.sh`,
   `scripts/server/common.sh` and the docs). Push it, and open a draft PR so it isn't lost.
   `apps/core/settings_metadata.py` is modified but **unstaged**. I'll look at its diff and
   ask before it goes anywhere.
2. `git fetch`, then `git switch -c fix/KAN-<new>-certbot-dreamhost-v1 origin/main`. Approving
   this plan approves this one switch.
3. File the new Jira **Bug**, linked to KAN-337, and put its key in the branch name. Commit the
   plan on its own, push it, and open a draft PR. Comment the PR URL on the ticket.

## Verification

1. **Live smoke from the scratchpad, before touching the live hooks.** Copy both scripts to
   UAT, under `/tmp` or `~ubuntu`, not `/opt/docketworks/certbot-hooks`. Run them under
   `sudo`, with the new key file, `CERTBOT_DOMAIN=docketworks.site` and two throwaway
   values:
   - add value A, then add value B;
   - `dig` the authoritative NS until both appear, and record how long that takes;
   - clean up both and confirm they're gone;
   - run cleanup again and confirm the 404 path;
   - run auth with a bogus key and confirm a 401 with the body printed and exit 1.

   Repeat the add and remove for `morrissheetmetal.co.nz` with a subdomain, to exercise the
   zone walk.
2. Commit-tier hooks: shellcheck runs through `scripts/server/test_server_templates.sh`.
   No unit test, because these are bash hooks (ADR 0025).
3. After the release deploys: `sudo certbot renew --dry-run` on UAT, then on prod. Then run
   `sudo certbot certificates` once the real timer has renewed, and check the expiry dates
   have moved.

## Open issues

- [x] Ticket: KAN-384 (Bug), linked to KAN-337.
- [x] `apps/core/settings_metadata.py`: committed on `chore/snadly-repository`, PR #233.
- [ ] Merge: the owner said to merge once this passes code review. It's stacked on #233
  (main's lockfile fails `npm audit`, which the sweep in #233 fixes), so #233 must merge
  first. Then retarget to main.
- [x] Review 1 (`/code-review high`): the auth hook refused a retried value, and cleanup
  exited 1 on a failed zone lookup. Both fixed in `61e1f699` and verified live. The live
  duplicate answer is `dns_record_already_exists`, not acme.sh's `duplicate`.
- [ ] Review 1, pre-existing (owner's call): `server-setup.sh --dreamhost-key <KEY>` puts
  the key in argv for the whole setup run, the same leak class as KAN-337.
  Recommendation: have the flag read the key from stdin, in the KAN-337 follow-up with the
  `instance.sh` renderers.
- [x] `DNS-FLIP.md` (UAT `~/dr/`) used legacy calls for the A-record flip. The v1
  replacement was tested on a throwaway A record and handed over as paste-ready text. An A
  record takes `fields.ip`, not `fields.content`, and a flip takes 4–9 minutes, not 1.
- [x] Step 1 (2027-01-01, UAT, live key). Add, a second value under the same name, remove,
  and remove-again all pass for `docketworks.site`. The zone walk for
  `smoke-test.morrissheetmetal.co.nz` finds `morrissheetmetal.co.nz`. A bogus key gets 401,
  the body is printed, and the hook exits 1. Writes and deletes land on each nameserver
  asynchronously.
- [x] Stale challenge value `LSSW-…` removed with the new cleanup hook.
