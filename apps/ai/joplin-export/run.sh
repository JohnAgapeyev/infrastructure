#!/usr/bin/env bash
# joplin-export job script (embedded into the joplin-export-script
# ConfigMap by kustomize configMapGenerator - this file is the single
# source of truth).
#
# Pipeline (AI-2): the OFFICIAL Joplin CLI runs as one more sync client of
# the owner's existing Nextcloud WebDAV sync target (like their phone),
# exports a clean markdown tree (notebook folders, title-named files), and
# upserts it into OpenViking. Nothing anywhere reads the raw Joplin sync
# directory (internal uuid/metadata format - rejected by design, D4).
#
# H2 phase (2026-10-21): the OpenViking upsert leg (`ov add-resource` +
# the @openviking/cli install + the ovcli.conf copy + `ov language`) is
# RESTORED (precise revert of OC-2 / 0f98098) - openclaw is disabled and
# Hermes + OpenViking are the agent + memory again. Memory-gap note: notes
# added between OC and H2 were never in OpenViking; the first upsert run
# after this restore backfills them (upsert semantics: changed files
# re-embed, missing content drops out). VERIFY the first run fits the
# 600s deadline (raised from 300s 2026-10-27: backup/torrent IO storms
# make even steady-state runs 2+ min) - the original AI phase bootstrapped
# the FIRST sync via a one-off pod because the initial vault download
# overran it (same trick applies if the first backfill upsert overruns).
#
# Pinned versions live below; bump deliberately (operations.md "AI ops"),
# Dependabot cannot see npm versions inside this script (same accepted
# limitation as K3S_VERSION).
#
# VERIFY items for the first live run (checked against Joplin CLI docs):
# - one-shot commands are non-interactive BY DEFAULT; there is NO global
#   --non-interactive flag (2026-10-18: "Unknown flag: --non-interactive")
# - sync target numbering, verified against joplin 3.7.1's own enum
#   (2026-10-18): 0 None, 2 File system, 3 OneDrive, 5 Nextcloud,
#   6 WebDAV, 7 Dropbox, 8 S3, 9/10/11 Joplin Server/Cloud/SAML.
#   WebDAV (6) + the full dav URL from JOPLIN_SYNC_URL is the direct
#   mapping of the desktop client's config.
set -euo pipefail

JOPLIN_CLI_VERSION="3.7.1"
OV_CLI_VERSION="0.4.23"

# 0. clean any stale temp export from an interrupted previous run
rm -rf /work/state/.export.* || true

# 0b. bound the Joplin CLI's own profile log (2026-11-30 diagnosis: 156MB
#     after 6 weeks, ~3.5MB/day, never rotated on its own - and it was
#     syncing to B2 nightly before the exclude landed). The CLI appends
#     to it on every run, but only holds the file open DURING a run, so
#     rotating here (before the CLI starts) is safe. Keep the last 10MB
#     when it passes 50MB - operations.md treats this log as diagnosis
#     gold ("connection errors do NOT fail the sync" lives here), so
#     rotate, never truncate blind.
JOPLIN_LOG="$JOPLIN_PROFILE/log.txt"
if [ -f "$JOPLIN_LOG" ] && [ "$(stat -c%s "$JOPLIN_LOG")" -gt 52428800 ]; then
  tail -c 10485760 "$JOPLIN_LOG" > "$JOPLIN_LOG.rot" \
    && mv "$JOPLIN_LOG.rot" "$JOPLIN_LOG"
  echo "joplin-export: rotated $JOPLIN_LOG (kept last 10MB)"
fi

# 1. install pinned CLIs into the persistent npm prefix - ONLY when the
#    pinned versions are not already installed there. Steady-state runs
#    must NOT depend on registry.npmjs.org: 2026-10-26 lesson, a transient
#    registry tarball 404 (bowser-2.15.0.tgz) failed BOTH pods of a job
#    (backoffLimit 1) and paged KubeJobFailed while the CLI was already
#    installed and fine - with a */5 schedule + pinned versions, a
#    per-run reinstall only buys registry flakiness. Output NOT silenced:
#    2026-10-18 lesson - an OOM here leaves completely empty job logs.
installed_version() {
  [ -f "$NPM_PREFIX/lib/node_modules/$1/package.json" ] \
    && node -p "require('$NPM_PREFIX/lib/node_modules/$1/package.json').version" 2>/dev/null || true
}
if [ "$(installed_version joplin)" = "$JOPLIN_CLI_VERSION" ] \
  && [ "$(installed_version @openviking/cli)" = "$OV_CLI_VERSION" ]; then
  # CAVEAT: npm writes package.json before unpacking the tree, so a
  # half-written (OOM-killed) install can still pass this check. If a
  # skip-installed CLI misbehaves: rm -rf /srv/appdata/joplin-cli/npm
  # (host path) and the next run reinstalls from scratch.
  echo "joplin-export: pinned CLIs already installed (joplin@${JOPLIN_CLI_VERSION}, @openviking/cli@${OV_CLI_VERSION}) - skipping npm install"
else
  # First run or version bump: hit the registry, but prefer the persistent
  # cache (--prefer-offline: no staleness revalidation - versions are
  # exact-pinned, so cache-vs-registry drift is moot) and retry once -
  # a single transient 404/EAGAIN must not burn the run's backoff budget.
  npm install -g --prefix "$NPM_PREFIX" --no-audit --no-fund --prefer-offline \
    "joplin@${JOPLIN_CLI_VERSION}" "@openviking/cli@${OV_CLI_VERSION}" \
    || npm install -g --prefix "$NPM_PREFIX" --no-audit --no-fund --prefer-offline \
      "joplin@${JOPLIN_CLI_VERSION}" "@openviking/cli@${OV_CLI_VERSION}"
fi

# 1b. some npm tarballs ship JS bin entry points WITHOUT the exec bit
#     (seen 2026-10-18: @openviking/cli bin/ov.mjs 644 -> "Permission
#     denied"); resolve each bin symlink and fix the bit ourselves
for link in "$NPM_PREFIX"/bin/*; do
  [ -L "$link" ] && chmod +x -- "$(readlink -f "$link")" 2>/dev/null || true
done

# 2. ov CLI config (H2 restore): the Secret mount is read-only and
#    `ov language` writes to the config file - copy it into the writable
#    state dir first
cp /work/secrets/ovcli.conf "$OPENVIKING_CLI_CONFIG_FILE"
ov language en

# 3. Joplin CLI: configure (idempotent) + sync as an additional WebDAV
#    client of the same target the desktop/mobile clients use. One-shot
#    commands are non-interactive by themselves. WebDAV = target 6.
joplin --profile "$JOPLIN_PROFILE" config sync.target 6
joplin --profile "$JOPLIN_PROFILE" config sync.6.path "$JOPLIN_SYNC_URL"
joplin --profile "$JOPLIN_PROFILE" config sync.6.username "$JOPLIN_NC_USER"
joplin --profile "$JOPLIN_PROFILE" config sync.6.password "$JOPLIN_NC_APP_PASSWORD"
joplin --profile "$JOPLIN_PROFILE" sync

# 4. export to a fresh temp dir, then REPLACE the visible export tree
#    (only reader is step 5, which runs strictly after the swap; deletions
#    must reach step 5, hence the full replace - no stale leftovers)
TMP=$(mktemp -d /work/state/.export.XXXXXX)
joplin --profile "$JOPLIN_PROFILE" export --format md "$TMP/out"
find "$JOPLIN_EXPORT_DIR" -mindepth 1 -delete
cp -a "$TMP/out/." "$JOPLIN_EXPORT_DIR/"
rm -rf "$TMP"

# 5. upsert into OpenViking: an add_resource with an explicit existing `to`
#    REFRESHES the target - changed files re-embed, unchanged content is
#    reused, files missing from the source drop out. NEVER pass
#    --watch-interval here: watch_interval <= 0 with an explicit `to` can
#    pause/409 against watch ownership rules; there is no watch on this
#    target and we want none (the job IS the cadence).
#
#    BOUNDED RETRY (2026-11-30 lesson): the server's add_resource acquires
#    the target tree lock NON-BLOCKING ("lock acquire timed out after
#    0ms" - openviking.storage.errors.LockAcquisitionError). When the
#    PREVIOUS tick's ingestion is still running (OpenRouter embedding
#    batches were observed at 4-27s/call), the next */5 tick's upsert
#    fails instantly, the job's single backoff hits the same lock, and
#    three consecutive ticks burned BackoffLimitExceeded (2026-11-19/20,
#    JoplinExportFailingStreak paged ~23h). A lock collision is TRANSIENT
#    by nature - the ingestion always finishes and releases - so retry
#    instead of failing the job: 3 attempts, 60s apart (worst case +120s,
#    well inside the 600s deadline; steady runs are ~10s). Only a
#    systematically broken target still fails loudly, which is exactly
#    what JoplinExportFailingStreak exists to catch.
upsert_attempts=3
until ov add-resource "$JOPLIN_EXPORT_DIR" --to viking://resources/joplin; do
  upsert_attempts=$((upsert_attempts - 1))
  if [ "$upsert_attempts" -le 0 ]; then
    echo "joplin-export: ov add-resource failed after 3 attempts - failing the job (JoplinExportFailingStreak will catch systematic breakage)" >&2
    exit 1
  fi
  echo "joplin-export: ov add-resource failed (likely ingestion lock contention or a transient server error) - retrying in 60s, $upsert_attempts attempt(s) left"
  sleep 60
done
