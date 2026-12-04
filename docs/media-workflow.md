# Media workflow

(Filled in during Phase 4-6. Draft below from PLAN.md.)

## Request flow (verified end-to-end 2026-09-13)

Seerr (http://seerr.lan) -> Radarr/Sonarr -> qBittorrent (category) -> import
via hardlink (nlink=2 verified) -> library rename to `[tmdbid/tvdbid]` format
-> Jellyfin library update via Connect -> Seerr "Available".

Test run: one public-domain film via 1337x/YTS -> imported
and visible in Jellyfin, then removed. Public-tracker releases score -10000
(LQ/Obfuscated CFs) as designed; the arr stack still grabs them when manually
selected or when nothing better exists.

Notes:
- Legacy pre-migration torrents in categories Movies/TV sit in the arr queue
  as "completed/warning: unable to parse" (cosmetic). Some parsed and
  re-imported as "upgrades"; the replaced links land in
  `/srv/Media/Torrents/.recycle` (same inode, 14-day cleanup).
- Radarr 5.28.0 could not authenticate to qBittorrent 5.2.3 (qb 5.2 returns
  HTTP 204 on login; fixed in Radarr >= 6.3.0) - that is why Radarr runs 6.3.0.
- Radarr `chownGroup` is left empty: the group name `media` does not exist
  inside LSIO containers ("Unknown group"). Setgid dirs + UMASK=002 already
  give group media write access.
- qBittorrent WebUI whitelist is 10.0.0.0/24 ONLY (LAN). The earlier
  10.42.0.0/16 entry broke arr client logins (204 login vs "Ok." body).
  Cluster clients authenticate with credentials (secrets/qbittorrent.env).

## Categories (qBittorrent)

Existing categories were REUSED (519 torrents reference them); two new ones
added (2026-09-13):

| Category | Save path | Used by |
|---|---|---|
| Movies | `/srv/Media/Torrents/completed/movies` (stored as `/srv/misc/torrents/completed/movies`, resolves via compat mount) | Radarr download client |
| TV | `/srv/Media/Torrents/completed/tv` (stored as `/srv/misc/torrents/completed/tv`, resolves via compat mount) | Sonarr TV client |
| anime-sonarr | `/srv/Media/Torrents/completed/anime` | Sonarr anime client (tagged `anime`) |
| manual | `/srv/Media/Torrents/completed/manual` | manual multi-season packs |
| Anime | `/srv/Media/Anime` | anime batches (Shoko by hash) |
| Porn | `/srv/Media/Porn` | unchanged, no arr integration |

WebUI settings applied via API (Phase 2): localhost auth bypass ON; subnet
whitelist bypass ON (`10.0.0.0/24`, `10.42.0.0/16` - host and pod traffic);
queueing ON with max active downloads 5 / max active torrents 20 (NOTE: caps
concurrently-active seeding torrents at 20; 516 of 519 seed torrents are
queuedUP by design. Change `queueing_enabled`/`max_active_torrents` in
WebUI if seed throughput matters more than disk head-thrash protection);
pre-allocate ON; content layout Original; finished `.torrent` export to
`/srv/Media/Torrents/completed/torrents`.

## Multi-season packs

Sonarr rejects multi-season packs by design. Add the magnet in qBittorrent
with category `manual`; when complete: Sonarr -> Wanted -> Manual Import ->
`/srv/Media/Torrents/completed/manual/<pack>`; Sonarr parses each SxxEyy file
and hardlinks into the series folder. Anime batches: category `anime-direct`
(saves straight into `/srv/Media/Anime`); Shoko identifies by hash.

## Anime

Existing anime is owned by Shoko Server v5.3.3 (AniDB hash matching; scan
completed 2026-09-14: 3377 files, 225 series), exposed to Jellyfin through
Shokofin 6.0.5.11 in VFS mode: the plugin generates a virtual
Season/episode structure (symlinks) under
`/srv/appdata/jellyfin/Shokofin/VFS/<library-id>/`, and the Jellyfin
"Anime" library (Shows, Shoko-only providers) points at that VFS root.
Episodes resolve back to the real files under /srv/Media/Anime.

Operational notes (learned 2026-09-14):
- Shokofin maps a Jellyfin library folder to Shoko's import folder by
  sampling ~101 files and asking Shoko if it knows them. If the mapping
  fails (`IsMapped: false`, VFS stays empty), retrigger once Shoko has
  indexed the files: set `NeedsRefresh: true` on the library folder entry
  via the plugin configuration API, then POST /Library/Refresh.
- Keep the Shoko import folder's DropFolderType at "None": "Source" makes
  Shoko open files ReadWrite, which fails on the deliberately read-only
  media mount ("Failed to access" hash errors).
- Library structure is "Shoko Groups" (plugin setting
  DefaultLibraryStructure=Shoko_Groups -> UseGroupsForShows): each Shoko
  group renders as ONE show, with each member AniDB series as a season
  (e.g. a long-running franchise = S1..Final Season + Specials). Structure
  changes need a forced full VFS regeneration
  (IterativeVfsGeneration_ForceFullGenerationOnNextRefresh=true) plus a
  library scan.

Sonarr handles NEW anime via root folder /srv/Media/Anime + profile
"Anime"; Shoko's watcher (SignalR -> Shokofin) picks the new files up
automatically.

## Quality / upgrades

Quality bands (recyclarr-synced). Band semantics: qualities list =
ceiling; until_quality (= the *arr cutoff) = what "done" means;
until_score ("Upgrade Until Custom Format Score") = churn appetite.
until_score 10000 = "any score improvement is worth a re-download" - that
manufactured the partial-pack/missingFiles waste; values cap it.

RESTRUCTURE 2026-12-04: the bands SWAPPED semantic roles to match owner
intent. HD->UHD Upgrade is now the DEFAULT 4K band ("arbitrary movie,
decent quality, up to 4K encodes, never remux"); UHD Preferred was renamed
"Max Quality (Remux)" and is the explicit remux/spectacle band (beloved,
gorgeous, worth-the-disk). LESSON recorded: until_quality only stops
SEARCHING - allowed-but-higher qualities still upgrade via RSS pushes
(the old UHD Preferred allowed Remux-2160p above its WEBDL-2160p cutoff
and leaked ~7T of remuxes Sep-Dec 2026). A band that must not take a
quality must NOT list it in qualities (ceiling), not just below its
until_quality.

### Library classification (2026-12-04, post-restructure reassignment)

Reassignment executed via *arr API (movie/series editor bulk PUTs), owner
sign-off same day. Per-item title lists are deliberately NOT recorded in
docs - the *arr DBs are the source of truth for per-item assignments.

Radarr 285 movies: 92 on Max Quality (Remux) - the deliberate remux
collection (the 2026-10-13 "deserves the best" list moved over
wholesale, plus the kept animation/superhero remuxes per the
2026-10-13 owner decision, plus 5 owner-picked pending titles); 171 on
HD->UHD Upgrade (default 4K-encode band; includes 14 owner-demoted
ex-leaked remuxes whose remux files are legacy cleanup items pending
deletion + regrab-as-encode); 22 on 1080p Good Enough.

Sonarr 47 series: HD->UHD Upgrade 8 (recent/prestige TV, 4K-encode
upgrades). Max Quality (Remux) 1 (owner-picked 4K remux band; its 8
remux-1080p eps are intentional, no UHD source exists so no new
downloads expected). Anime 9 (ongoing/airing; one moved in from
1080p Good Enough for anime CF scoring). Anime 4K 1 (flashy/artsy
pilot use). Anime Archive 9 (finished, pack frozen; two of them carry
124 remux eps total - owner decided they stay Archive, NOT Anime Remux
(Special); those eps are legacy cleanup items). Anime Remux (Special):
unused by design (anime movies / rare key shows, none assigned yet).
1080p Good Enough 19 (back-catalog TV; one holds 96 legacy remux eps =
cleanup items).

Historical 2026-10-13 classification (pre-restructure): 26 on HD->UHD
Upgrade as the remux band, 229 on UHD Preferred as default, 22 Good
Enough; Sonarr 7 on TV UHD Preferred, 1 anime series on the Anime
profile with a remux cutoff.

### Active downgrades (2026-10-13)

13 Good Enough titles holding 45-80G 4K remuxes (756G) were actively
downgraded: profile -> 1080p Good Enough FIRST, then the 4K library file
deleted via API, then MoviesSearch queued the 1080p regrab (~20G each).
Titles deliberately not recorded; the pattern is what matters. Sequence
matters: delete-while-on-a-4K-band would
regrab 4K. The old 4K torrent side (still seeding) gets noHL-tagged and
moved to .qbm-recycle by the nightly run; recycle must be emptied
(empty_after_x_days: 14) to actually reclaim the ~756G. Animation and
superhero 4K remuxes were kept by owner decision (4K HDR animation +
action spectacle is where 4K earns its size).

| Band (both apps) | Ceiling | Cutoff | until_score | For |
|---|---|---|---|---|
| HD->UHD Upgrade | Bluray-2160p | WEBDL-2160p | 100 | default: "decent quality, up to 4K encodes, never remux" |
| Max Quality (Remux) | Remux | Remux (2160p; 1080p in Sonarr anime remux) | 500 | spectacle: "beloved, gorgeous, worth the disk" |
| 1080p Good Enough | Bluray-1080p (720p floor) | WEBDL-1080p | 100 | "don't care much"; 720p-only releases still import and upgrade if a 1080p ever appears |

Sonarr additionally: Anime (upgrades ON, cutoff WEBDL-1080p, until_score
100 - ongoing/airing shows, 1080p encodes only; mid-run supersession
breaks packs, accepted for ongoing shows), Anime Archive (upgradeAllowed
FALSE - finished series: best batch once, pack stays whole forever; flip
a series here when it ends; Sonarr's API requires a valid cutoff even
with upgrades off, hence the placeholder until_quality), Anime 4K
(2026-12-04: 1080p floor + 4K encodes, WEBDL-2160p cutoff, for flashy
artsy shows) and Anime Remux (Special) (2026-12-04:
up to BD remux; anime movies / tiny fraction of key shows; deliberately
mostly unused).

TRaSH profiles synced daily by recyclarr (05:30 CronJob, configmap
recyclarr-config - the configmap is the source of truth; API-side profile
edits are reverted by the next sync unless declared there); owner
deviations (x265 not penalised, Anime Dual Audio +1000 / Uncensored +500,
Remux Tier 01/02 +1900/+1850 on Anime Remux (Special)) unchanged.

## IPTorrents protection (2026-12-04)

IPT is ratio/seed-time TRACKED (two H&R warnings after the 2026-12-04
legacy cleanup deleted superseded IPT torrents). Owner requirements:
IPT torrents seed FOREVER and are removed ONLY by explicit owner action.
In place:
- IPT indexer DISABLED in Prowlarr (no new fetches will target it).
- All 1,016 IPT torrents carry the qb tag `IPTorrents`. IPT announce
  URLs never contain "iptorrents" - they rotate mirrors and carry the
  account passkey as a path segment (`https://<mirror>/<32-hex
  passkey>/announce`; mirrors seen: localhost.stackoverflow.tech,
  ssl.empirehost.me, routing.bgp.technology). Detection = passkey scan
  (domain lists rot); re-verify with a passkey scan before any future
  bulk torrent deletion.
- qbm config excludes `IPTorrents` from nohardlinks tagging on all
  three arr categories (configmap qbit-manage-config) -> IPT torrents
  never enter the noHL share-limits cleanup group; they fall through to
  the default group (no limits, seed forever). 13 IPT torrents that had
  ALREADY been noHL-tagged (library copies deleted by the legacy
  cleanup, tagged by the 04:45 run before protection existed) were
  stripped of noHL tags the same day.
- *arr download clients have removeCompletedDownloads=False (verified
  2026-12-04) - Radarr/Sonarr never delete torrents from qb.
- Seerr/Jellyfin/Shoko do not interact with the torrent client at all;
  no protection needed there.
- qbm --dry-run is NOT read-only for share_limits cleanup: it still
  performs the recycle-bin backup/move (only the final delete is
  skipped) - do not "just dry-run" it casually.

## Seeding cleanup / garbage collection (qbit_manage CronJob)

Owner intent (2026-10-12): seed forever WHILE content is in the library;
remove the torrent when its payload is no longer hardlinked into a
library (quality-rejected / superseded / library-deleted). NOT
age/ratio-based. The oracle for "in my library" is the HARDLINK (*arr
imports hardlink; payload files with st_nlink >= 2 ARE the library file
- verified inode-identical on two spot-checked library episodes).

Ongoing GC is `apps/media/qbit-manage/` (bobokun/qbit_manage v4.13.0,
CronJob 04:45 daily, dry-run toggle in its configmap):
- `tag_nohardlinks` on the *arr categories (Movies, TV, anime-sonarr):
  largest-file nlink check; links outside the torrent root = in library.
- `share_limits`: noHL-tagged torrents get 14d max/min seeding (old
  torrents removed next run; fresh supersessions seed up to 14d more);
  Stop action + qbm cleanup deletes through the recycle bin
  (`/srv/Media/Torrents/.qbm-recycle`, emptied after 14d - matches the
  *arr `.recycle` window; .torrent/.fastresume copies kept for re-add).
  The default group resets everything else to no limits (seed forever).
- Deliberately OFF: `recheck` (would RE-DOWNLOAD superseded/missingFiles
  content - never enable), `rem_orphaned` (revisit later),
  cat/tracker tagging (out of scope).
- qbm pod mounts BOTH path views (/srv/Media + /srv/misc/torrents):
  torrent history has mixed content_path forms; with only the
  /srv/misc view, every host-form torrent reads as no-hardlinks
  (first dry run showed 706 false noHL before the fix).
- qbm's no-hardlinks check is per-torrent LARGEST-FILE: a season pack
  whose biggest file was superseded gets cleaned even if other
  episodes are still linked - coarser than per-file.
- Dry-run caveat: `disable_qbt_default_share_limits` applies even in
  dry-run (qb global share limits got disabled during the first dry run).
- Legacy qb categories Anime (137) / Porn point INTO library dirs
  (pre-migration); excluded from nohardlinks, left seed-forever.

`scripts/qbit-cleanup.sh` remains for what qbm cannot do: the
missingFiles errored-entry sweep (87 entries at last run) and per-file
partial-pack reporting; run manually when desired.

Second dry run (2026-10-12, config as committed): Movies 103/353, TV
56/308, anime-sonarr 176/706 noHL; total 335. Spot-checks: three
superseded releases tagged; library-linked files not.

Live run 2026-10-12 (owner-approved): 336 tagged; 24 cleaned up (the
multi-year-seeded leftovers - qbm 4.13.0 parses time expressions as
SECONDS, so "14d" became an 840-day threshold; the committed config uses
MINUTES (20160) instead - ints bypass the parser. Fixed upstream in qbm
master). First live cleanup crashed on ENOSPC mid-run - the array had
refilled to 0 free (the freed 259G recycle space was consumed by
auto-resumed downloads: incomplete/ +109G = the 48 wanted downloads).

2026-10-12 emergency cleanups (all owner-approved):
- .qbm-recycle emptied early (259G; day-0 backups of the 24 cleaned
  torrents were lost with it - accepted).
- 39 stale partials under Torrents/incomplete deleted (+30G real; qb
  partials are sparse - 529G was logical size). List built from the qb
  API per-torrent file sets, suffix-aware (!qB temps of live downloads
  excluded); deleted via one-off pod as 1005:1003.
- rem_orphaned one-off: ABORTED INCOMPATIBLE - qbm's referenced-file
  matching cannot handle the mixed content_path forms (9568 false
  "orphans" incl. live seeding content; its safety threshold stopped
  deletion). Stays off; qbit-cleanup.sh covers incomplete/ precisely.
- End state: 56G free, all 26 prometheus targets up, jellyfin healthy.
- The nightly 04:45 qbm run now cleans eligible noHL torrents into
  .qbm-recycle (space reclaims when the bin empties after 14d; empty
  early once the classification is trusted to reclaim ~2TB sooner).

## qBittorrent seeding config (2026-10-12)

- Global ratio limit DISABLED (was max_ratio 10 + action super-seed:
  302 healthy torrents had silently flipped into super-seeding =
  initial-seeding mode, engineered to MINIMIZE upload to the swarm -
  exactly the wrong torrents to ration). Per-torrent super-seeding
  flags cleared (POST setSuperSeeding hashes=all value=false; this qb
  build does not expose super_seeding on the properties endpoint, so
  no API read-back - the 200 + prefs is the verification).
- Queueing DISABLED (all torrents seed concurrently - the "go wide"
  strategy), upload slots rate-based, fastest-upload choking,
  coalesced read/write. Upload cap 25 MB/s.
- qbm owns share limits per its share_limits groups (see above).

## Indexers

Prowlarr manages indexers and syncs them to Radarr/Sonarr. Public trackers
are the weak link; adding a private tracker later improves everything.
