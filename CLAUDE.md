# Dotfiles - Claude Code Context

## What This Is

A collection of zsh shell functions for WordPress development workflows. Used daily on macOS by a single developer working with WordPress sites hosted on remote servers.

## Architecture

### Symlink Pattern

`~/.shell-functions` is a symlink to `~/dotfiles/shell/`. The user's `~/.zshrc` sources all `*.sh` files from `~/.shell-functions/`. This means the files in `shell/` are the canonical source — there are no copies.

### Configuration System

- `shell/config.sh` — sets safe defaults, then loads user overrides from `.dotfiles-config`
- `.dotfiles-config` — lives in the repo root (git-ignored), contains sensitive values (API keys, passwords, SSH hosts)
- `config.sh` uses `pwd -P` to resolve the symlink and find `.dotfiles-config` relative to the real script directory (i.e. `~/dotfiles/.dotfiles-config`, not `~/.dotfiles-config`)

### Loading Pattern

Every function that needs configuration calls `load_dotfiles_config 2>/dev/null || true` at the top. This sets defaults first, then overlays the user's `.dotfiles-config` values.

## Key Variables in .dotfiles-config

- `WC_HOSTS` — space-separated SSH aliases for WooCommerce sites (used by `update-wc-db`)
- `CF_API_TOKEN` — Cloudflare API token (used by `cf-opt`, `cf-check`)
- `DEV_WP_PASSWORD` — local dev password (used by `dmcweb`, `pullprod` and `pullstage`; no default, must be set)
- `SSH_PROXY_HOST` — SSH proxy server name (used by `socksit`, `chromeproxy`)

## SSH Aliases

Remote servers use short SSH aliases (e.g. `aquacorp-l`, `toshiba-l`, `pelican-l`). These are defined in `~/.ssh/config`, not in this repo. The `-l` suffix typically indicates a live/production server.

## Staging Sites

`stageup`, `pushstage` and `stagedown` (deployment.sh) manage client preview sites on Keith at `<site>.dmctest.com.au`. The README's "Staging sites" section lists what each does and how staging is protected.

| Piece | Where |
|---|---|
| Account creation | `~/.claude/skills/keith-newsite/scripts/keith-newsite.zsh`, called by `stageup` (dry run, confirmation, real run) |
| Email blocker | `wp/dmc-staging-no-mail.php`, copied into staging's mu-plugins by `_stage_block_mail` |
| Personal data scrub | `wp/staging-scrub.php`, piped to `wp @stage eval-file -` by `_stage_scrub` (modes: `dry`, `counts`, `run`) |
| Account deletion | `_stage_keith_account`, run as root over the `keith` alias (DirectAdmin `CMD_API_SELECT_USERS`) |
| Copy steps | `_stage_push_db`, `_stage_push_code`, `_stage_push_files` and `_stage_settings`, shared by `stageup` (all four through `_stage_copy`) and `pushstage` (code by default) |
| Output | `_stage_*` helpers: banner, numbered steps, `_stage_table` box tables |

Gotchas:

- Shell snapshots (Claude Code) keep functions but drop plain variables, so the `_stage_*` helpers set colours and find `~/dotfiles/wp` on every call rather than in globals.
- Email must be blocked, and `WP_ENVIRONMENT_TYPE` set to `staging`, before any real database reaches staging: the mu-plugin only acts on staging sites.
- `stagedown` deletes only a plain `user` account whose single domain is `<site>.<staging domain>`; live accounts can share a plain name with staging ones (`speech` is staging, `speechsounds` is live). If the alias's user is missing on Keith it checks no other account holds the domain before touching local files.
- DirectAdmin stopped writing `AllowUsers` lines to Keith's sshd_config in 1.710 (Keith updated on 3 December 2026). keith-newsite now adds the line for each new account and `stagedown` removes it; both back up sshd_config to `/root` and reload sshd only after `sshd -t` passes.
- keith-newsite installs `~/.ssh/id_ed25519.pub`. The old `id_rsa` was retired from Keith on 4 December 2026.
- Lists such as `STAGING_PLUGINS_DELETE` must be split with `${=VAR}`: zsh does not split unquoted variables.

## Conventions

- All shell scripts are zsh, not bash
- Functions use kebab-case for public commands (e.g. `update-wc-db`, `cf-opt`)
- Functions use snake_case for internal/utility functions (e.g. `load_dotfiles_config`)
- Australian English in comments and output
- Security: sensitive values stay in `.dotfiles-config`, never hardcoded in committed files
