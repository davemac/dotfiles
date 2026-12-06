# WordPress Theme Deployment Functions
#
# Automated deployment functions for WordPress themes and sites.
# Handles initial setup and ongoing deployments to staging and production environments.
#
# ============================================================================
# FUNCTION INDEX
# ============================================================================
#
# Initial Deployment Functions:
# • stageup [--dry-run] [--user NAME] - Create a staging site on Keith and copy the local site to it
#   Features:
#   - Runs the keith-newsite dry run, asks for confirmation, then creates the account, database,
#     SSH alias and WordPress install (DNS is covered by the *.dmctest.com.au wildcard)
#   - Adds @stage to wp-cli.yml, copies the database (URLs rewritten) and wp-content including uploads
#   - Blocks all email (dmc-staging-no-mail mu-plugin) and scrubs personal data: non-admin users,
#     WooCommerce orders and comment authors anonymised; form entries and order notes deleted;
#     form uploads, customer downloads and WooCommerce logs never copied
#   - Applies staging settings, removes dev plugins, discourages search engines, prints the link
#   - pushstage --all finishes a run that stopped after the account was created
#
# • pushstage [--db | --all] [--dry-run] - Send local changes to the staging site
#   - Default: build the theme, copy themes and mu-plugins; the database is never touched
#   - --db also replaces the staging database (asks first; old one kept in ~/backup.sql)
#   - --all copies database, code, plugins and uploads, like stageup
#
# • stagedown [--dry-run]      - Remove a Keith staging site made by stageup
#   Features:
#   - Deletes the DirectAdmin account (files, database, certificate) and its sshd AllowUsers line
#     through the root 'keith' alias
#   - Removes the <site>-s block in ~/.ssh/config (with a backup), @stage in wp-cli.yml and the
#     keith-newsite credentials file and log
#   - Deletes only a plain user account holding just this staging site; asks you to type the account name
#
# Output: both commands print coloured box tables on a terminal (NO_COLOR turns colour off).
#
# • firstdeploy-prod           - Complete initial site deployment to production server
#   Features:
#   - Prompts for production database credentials and live URL
#   - Similar process to staging but with production configurations
#   - Uses @prod wp-cli alias for remote operations
#   - Omits staging-specific settings and plugins
#
# Ongoing Deployment Functions:
# • depto [options]            - Deploy theme files to staging or production
#   Options:
#   - -auto                   : Auto-detect theme directory and SSH alias
#   - -target [staging|production] : Specify deployment target (default: staging)
#   
#   Manual mode prompts:
#   - SSH alias (e.g., sitename-s for staging, sitename-l for production)  
#   - Theme directory name
#
#   Deployment includes:
#   - dist/ directory (compiled assets)
#   - PHP files (*.php)
#   - blocks/ directory (block definitions)
#   - acf-json/ directory (ACF field configurations)
#   - lib/ directory (custom libraries)
#   - Template directories (page-templates, post-types, taxonomies, template-parts)
#   - wp-cli/ directory (WP-CLI commands)
#   - woocommerce/ directory (WooCommerce customizations)
#   - source/php and source/images directories
#   - vendor/autoload.php and vendor/composer/ (Composer dependencies)
#
# Configuration:
# • Requires wp-cli with configured remote aliases (@stage, @prod)
# • Uses environment variables for API keys (WP_ACF_PRO_LICENSE, WP_GOOGLE_API_KEY)
# • Requires SSH access to target servers with proper key authentication
# • Expects rsync-exclude.txt file for file exclusion patterns
#
# ============================================================================

# For initial site deployment to production server
firstdeploy-prod() {
   current=${PWD##*/}
   cd ~/Sites/"$current" || return

   echo "Database name:"
   read dbname
   echo "Database user:"
   read dbuser
   echo "Database password:"
   read -rs dbpass
   echo
   echo "Live URL (no https://):"
   read liveurl

   # Validate SSH alias exists
   if ! grep -q "^Host ${current}-l$" ~/.ssh/config; then
       echo "Error: SSH alias '${current}-l' not found in ~/.ssh/config"
       return 1
   fi

   wp db export "${current}.sql"
   rsync "${current}.sql" "${current}-l":~/

   wp @prod core download --path=www --skip-content

   wp @prod config create --dbname="$dbname" --dbuser="$dbuser" --dbpass="$dbpass" --skip-check --extra-php <<PHP
   define( 'WP_DEBUG', false );
   define('SAVEQUERIES', false);
   define( 'DISALLOW_FILE_EDIT', true );
   define( 'WP_POST_REVISIONS', 5 );
   define( 'JETPACK_STAGING_MODE', true);
PHP

   wp @prod db import "${current}.sql"
   wp @prod search-replace "https://${current}.localhost" "https://${liveurl}" --all-tables --precise

   rsync --exclude-from "rsync-exclude.txt" wp-content "${current}-l":~/www

   load_dotfiles_config 2>/dev/null || true
   # Remove the local dev tools only. STAGING_PLUGINS_DELETE is not used here: it includes wp-seopress,
   # which live sites need.
   wp @prod plugin deactivate ${=DEV_PLUGINS_ACTIVATE:-query-monitor acf-theme-code-pro} 2>/dev/null
   wp @prod plugin delete ${=DEV_PLUGINS_ACTIVATE:-query-monitor acf-theme-code-pro} 2>/dev/null
   wp @prod rewrite flush
}

# Creates a staging site on Keith for the current local site and copies the site to it.
#
# Usage, from ~/Sites/<site> or its theme folder:
#   stageup                  # Dry run of the Keith account, confirm, create, copy, print the link
#   stageup --dry-run        # Checks and plan only; nothing is created or copied
#   stageup --user <name>    # Keith username when the folder name is not 3-16 lowercase letters/digits
#   pushstage --all          # Staging account already exists (an earlier stageup stopped part way): copy everything
#
# The Keith username is the site folder name, or <site>stg when the live site (<site>-l) is on Keith,
# because the live account already owns the bare name. The address is always <site>.dmctest.com.au.
#
# DNS needs no step: *.dmctest.com.au is a proxied wildcard pointing at Keith (added 5 December 2026).
# The Keith account, database, PHP, SSH key, ~/.ssh/config alias and WordPress install come from the
# keith-newsite skill script, which also writes wp-config.php, so no credentials are asked for here.
# After this, `pushstage` sends code changes (add --db or --all for the database).
stageup() {
   local dry_run=0 user=""
   local usage="Usage: stageup [--dry-run] [--user <keith-username>]"
   while (( $# )); do
       case $1 in
           --dry-run) dry_run=1 ;;
           --user)
               if (( $# < 2 )) || [[ $2 == -* ]]; then
                   _stage_error "--user needs a name." "$usage"
                   return 1
               fi
               shift; user=$1 ;;
           -h|--help) print -r -- "$usage"; return 0 ;;
           *) _stage_error "Unknown option: $1" "$usage"; return 1 ;;
       esac
       shift
   done

   # Work from the site root, even when started in the theme folder.
   local site
   site=$(_stage_site_root) || return 1
   cd ~/Sites/"$site" || return 1

   load_dotfiles_config 2>/dev/null || true
   # Live sites on Keith already own the bare site name as their username, so staging takes <site>stg.
   local keith_ip=170.249.199.210
   if [[ -z $user ]]; then
       user=$site
       [[ $(ssh -G "${site}-l" 2>/dev/null | awk '$1 == "hostname" { print $2 }') == "$keith_ip" ]] && user="${site}stg"
   fi
   local alias="${site}-s"
   local domain="${site}.${STAGING_DOMAIN:-dmctest.com.au}"
   local newsite=~/.claude/skills/keith-newsite/scripts/keith-newsite.zsh
   local tag=""
   (( dry_run )) && tag="DRY RUN"

   _stage_banner "stageup" "$site  ->  https://$domain" "$tag"
   _stage_table \
       "d:Local site"$'\t'"~/Sites/$site  ($site.localhost)" \
       "d:Staging address"$'\t'"g:https://$domain" \
       "d:Keith account"$'\t'"$user" \
       "d:SSH alias"$'\t'"$alias"

   if [[ ! $user =~ '^[a-z][a-z0-9]{2,15}$' ]]; then
       _stage_error "Keith username '$user' must be 3-16 lowercase letters or digits, starting with a letter." "Pass a shorter one with: stageup --user <name>"
       return 1
   fi
   if [[ ! -x $newsite ]]; then
       _stage_error "keith-newsite script not found at $newsite."
       return 1
   fi
   if [[ $(ssh -G "$alias" 2>/dev/null | awk '$1 == "hostname" { print $2 }') != "$alias" ]]; then
       _stage_warn "Staging already exists: '$alias' is in ~/.ssh/config." "Use pushstage to send changes, or pushstage --all if an earlier stageup stopped before copying the site."
       return 1
   fi
   _stage_check_wpcli_alias "$alias" || return 1

   _stage_newsite_plan "$newsite" --alias "$alias" "$user" "$domain" || return 1
   _stage_plan_steps "$site" "$alias" "$domain"

   if (( dry_run )); then
       _stage_done_dry "Nothing was created or copied."
       return 0
   fi

   _stage_confirm "Create $domain on Keith and copy $site to it?" || { _stage_note "Stopped. Nothing was created."; return 1; }

   _stage_step 1 6 "Keith account" "keith-newsite, a few minutes"
   "$newsite" --alias "$alias" "$user" "$domain" 2>&1 | _stage_newsite_filter
   if (( pipestatus[1] )); then
       _stage_error "keith-newsite stopped." \
           "If it says to re-run with --resume: ${newsite/#$HOME/~} --resume --alias $alias $user $domain" \
           "Then finish with: pushstage --all"
       return 1
   fi
   _stage_step 2 6 "wp-cli.yml"
   _stage_write_wpcli_alias "$alias"
   if ! _stage_copy "$site" "$alias" "$domain" 3; then
       _stage_error "The copy stopped." "Fix the error above, then run: pushstage --all"
       return 1
   fi
   _stage_ready "$domain"
}

# Removes a Keith staging site made by stageup: deletes the DirectAdmin account (its files, database
# and certificate), then the <site>-s block in ~/.ssh/config, @stage in wp-cli.yml and the
# keith-newsite credentials file and log.
#
# Usage, from ~/Sites/<site> or its theme folder:
#   stagedown --dry-run      # Shows what would be removed; changes nothing
#   stagedown                # Shows the same, then asks you to type the account name to confirm
#
# Guards: the alias must point at Keith, and every domain on the account must end in the staging
# domain (dmctest.com.au), so a live site's account is always refused. Deleting the account cannot
# be undone; staging is only a copy, so nothing is lost that pushstage or stageup cannot rebuild.
stagedown() {
   local dry_run=0
   local usage="Usage: stagedown [--dry-run]"
   while (( $# )); do
       case $1 in
           --dry-run) dry_run=1 ;;
           -h|--help) print -r -- "$usage"; return 0 ;;
           *) _stage_error "Unknown option: $1" "$usage"; return 1 ;;
       esac
       shift
   done

   local site
   site=$(_stage_site_root) || return 1
   cd ~/Sites/"$site" || return 1
   load_dotfiles_config 2>/dev/null || true
   local staging_domain=${STAGING_DOMAIN:-dmctest.com.au}
   local alias="${site}-s" domain="${site}.${staging_domain}" keith_ip=170.249.199.210
   local tag=""
   (( dry_run )) && tag="DRY RUN"
   _stage_banner "stagedown" "$site  ->  https://$domain" "$tag"

   if [[ $(ssh -G "$alias" 2>/dev/null | awk '$1 == "hostname" { print $2 }') != "$keith_ip" ]]; then
       _stage_error "'$alias' is not a Keith staging alias in ~/.ssh/config, so there is nothing for stagedown to remove."
       return 1
   fi
   local user
   user=$(ssh -G "$alias" 2>/dev/null | awk '$1 == "user" { print $2 }')

   # What is on Keith (read-only).
   _stage_heading "On Keith" "checked now, nothing changed"
   local -A info
   local line
   for line in "${(@f)$(_stage_keith_account inspect "$user" "$domain" "$staging_domain")}"; do
       [[ $line == *=* ]] && info[${line%%=*}]=${line#*=}
   done
   case ${info[STATUS]} in
       ok)
           _stage_table \
               "d:Account"$'\t'"b:$user" \
               "d:Domains"$'\t'"${info[DOMAINS]}" \
               "d:Databases"$'\t'"${info[DBS]:-none}" \
               "d:Disk used"$'\t'"${info[SIZE]:-unknown}" \
               "d:Created"$'\t'"${info[CREATED]:-unknown}" ;;
       missing)
           _stage_warn "Account '$user' no longer exists on Keith." "Only the local entries below will be removed." ;;
       refuse-other-domains)
           _stage_error "Account '$user' has domains outside $staging_domain: ${info[DOMAINS]} ${info[POINTERS]}" "It looks like a live site, so stagedown will not touch it."
           return 1 ;;
       refuse-domain-mismatch)
           _stage_error "Account '$user' does not hold $domain (it has: ${info[DOMAINS]})." "Check ~/.ssh/config for $alias."
           return 1 ;;
       refuse-several-sites)
           _stage_error "Account '$user' holds more than this site: ${info[DOMAINS]}" "Deleting it would remove them all, so stagedown will not. Remove the account in DirectAdmin if that is what you want."
           return 1 ;;
       refuse-not-user)
           _stage_error "Account '$user' is a DirectAdmin ${info[USERTYPE]:-unknown} account, not a plain user." "Deleting it could remove the accounts under it, so stagedown will not touch it."
           return 1 ;;
       refuse-held-elsewhere)
           _stage_error "Account '$user' does not exist, but $domain belongs to account '${info[OWNER]}'." "The User line for $alias in ~/.ssh/config is out of date, so stagedown will not remove anything."
           return 1 ;;
       *)
           _stage_error "Could not check account '$user' on Keith." "Is the root alias 'keith' working?"
           return 1 ;;
   esac

   # What is on this Mac.
   local creds=~/.config/keith-newsite/$domain
   local -a local_rows
   local ssh_block
   ssh_block=$(_stage_ssh_block "$alias") || return 1
   local_rows+=("d:~/.ssh/config"$'\t'"Host $alias block ($(print -r -- "$ssh_block" | grep -c .) lines)")
   local remove_stage=0
   if [[ -f wp-cli.yml ]] && grep -q '^@stage:' wp-cli.yml; then
       if _stage_check_wpcli_alias "$alias" 2>/dev/null >/dev/null; then
           remove_stage=1
           local_rows+=("d:wp-cli.yml"$'\t'"@stage block")
       else
           local_rows+=("d:wp-cli.yml"$'\t'"y:@stage points elsewhere, so it is kept")
       fi
   fi
   [[ -f $creds.txt ]] && local_rows+=("d:Credentials"$'\t'"~${creds#$HOME}.txt")
   [[ -f $creds.log ]] && local_rows+=("d:Run log"$'\t'"~${creds#$HOME}.log")
   _stage_heading "On this Mac"
   _stage_table "${local_rows[@]}"

   if (( dry_run )); then
       _stage_done_dry "Nothing was removed."
       return 0
   fi

   local B D G R Y C N; _stage_colours
   print -r -- ""
   print -r -- "${R}${B}This deletes https://$domain and everything in it. It cannot be undone.${N}"
   local answer
   read "answer?Type the account name (${B}$user${N}) to confirm: "
   if [[ $answer != "$user" ]]; then
       _stage_note "Stopped. Nothing was removed."
       return 1
   fi

   if [[ ${info[STATUS]} == ok ]]; then
       _stage_step 1 2 "Delete the account on Keith"
       local result
       local -A del
       for line in "${(@f)$(_stage_keith_account delete "$user" "$domain" "$staging_domain")}"; do
           [[ $line == *=* ]] && del[${line%%=*}]=${line#*=}
       done
       case ${del[STATUS]} in
           deleted) ;;
           still-deleting)
               _stage_error "DirectAdmin accepted the deletion but the account was still there after two minutes." "Nothing on this Mac was changed. Run stagedown again shortly to finish."
               return 1 ;;
           *)
               _stage_error "Keith did not confirm the deletion (${del[STATUS]:-no answer})." "${del[DETAIL]:-Check DirectAdmin.} Nothing on this Mac was changed."
               return 1 ;;
       esac
       _stage_ok "Account $user deleted on Keith"
       case ${del[SSHD]} in
           removed) _stage_ok "Removed AllowUsers $user from Keith's sshd_config" ;;
           failed) _stage_warn "Could not remove 'AllowUsers $user' from Keith's sshd_config (left as it was)." "Remove that line by hand." ;;
       esac
   fi

   _stage_step 2 2 "Remove local entries"
   if ! _stage_remove_ssh_block "$alias"; then
       _stage_error "Could not remove Host $alias from ~/.ssh/config." "The credentials file was kept. Fix the problem, then run stagedown again to finish."
       return 1
   fi
   _stage_ok "Removed Host $alias from ~/.ssh/config (backup: ~/.ssh/config.stagedown-bak)"
   if (( remove_stage )); then
       if ! { awk '/^@stage:/ { skip = 1; next } skip && /^[^ \t]/ { skip = 0 } !skip' wp-cli.yml > wp-cli.yml.tmp && mv wp-cli.yml.tmp wp-cli.yml; }; then
           rm -f wp-cli.yml.tmp
           _stage_error "Could not remove @stage from wp-cli.yml." "The credentials file was kept."
           return 1
       fi
       _stage_ok "Removed @stage from wp-cli.yml"
   fi
   rm -f "$creds.txt" "$creds.log" && _stage_ok "Deleted the credentials file and run log"

   print -r -- ""
   print -r -- "${G}${B}Staging for $site is gone.${N} Run stageup to make it again."
}

# Prints the site folder name, working from the site root or anywhere inside it.
_stage_site_root() {
   local site=${${PWD%%/wp-content*}##*/}
   if [[ ! -f ~/Sites/$site/wp-config.php ]]; then
       _stage_error "No wp-config.php in ~/Sites/$site." "Run this from a site folder in ~/Sites."
       return 1
   fi
   print -r -- "$site"
}

# Inspects or deletes a Keith account as root, over the 'keith' alias. Prints KEY=VALUE lines;
# STATUS is ok, missing, refuse-other-domains, refuse-domain-mismatch, deleted or failed.
# Delete only happens after the same domain checks as inspect pass.
# Arguments: inspect|delete, account, expected domain, staging domain.
_stage_keith_account() {
   {
       printf '%s=%q\n' MODE "$1" U "$2" D "$3" SD "$4"
       cat <<'REMOTE'
users=/usr/local/directadmin/data/users
[[ $U =~ ^[a-z][a-z0-9]{2,15}$ ]] || { echo STATUS=failed; exit 0; }
if [[ ! -d $users/$U ]]; then
    # Before calling the account gone, make sure no other account holds the domain.
    owner=$(grep -lxF -- "$D" "$users"/*/domains.list 2>/dev/null | head -1)
    [[ -z $owner ]] && owner=$(grep -lF -- "$D=" "$users"/*/domains/*.pointers 2>/dev/null | head -1)
    if [[ -n $owner ]]; then
        owner=${owner#$users/}; echo "OWNER=${owner%%/*}"; echo STATUS=refuse-held-elsewhere
    else
        echo STATUS=missing
    fi
    exit 0
fi
usertype=$(grep '^usertype=' "$users/$U/user.conf" 2>/dev/null | cut -d= -f2-)
echo "USERTYPE=$usertype"
doms=$(cat "$users/$U/domains.list" 2>/dev/null)
ptrs=$(cat "$users/$U"/domains/*.pointers 2>/dev/null | cut -d= -f1)
echo "DOMAINS=$(echo $doms)"
echo "POINTERS=$(echo $ptrs)"
echo "SIZE=$(du -sh "/home/$U" 2>/dev/null | cut -f1)"
echo "DBS=$(mysql --defaults-extra-file=<(da my-cnf) -N -e "SHOW DATABASES LIKE '${U}\_%'" 2>/dev/null | tr '\n' ' ')"
created=$(grep '^date_created=' "$users/$U/user.conf" 2>/dev/null | cut -d= -f2-)
echo "CREATED=$created"
[[ $usertype == user ]] || { echo STATUS=refuse-not-user; exit 0; }
[[ -n $doms ]] || { echo STATUS=refuse-other-domains; exit 0; }
for x in $doms $ptrs; do
    case $x in *."$SD") ;; *) echo STATUS=refuse-other-domains; exit 0 ;; esac
done
grep -qxF -- "$D" <<<"$doms" || { echo STATUS=refuse-domain-mismatch; exit 0; }
[[ $doms == "$D" ]] || { echo STATUS=refuse-several-sites; exit 0; }
if [[ $MODE != delete ]]; then echo STATUS=ok; exit 0; fi
resp=$(curl -s -m 180 -K - <<CFG
url = "$(da api-url)/CMD_API_SELECT_USERS"
data-urlencode = "confirmed=Confirm"
data-urlencode = "delete=yes"
data-urlencode = "select0=$U"
CFG
)
rc=$?
for i in $(seq 1 60); do
    if [[ ! -d $users/$U ]]; then
        # DirectAdmin no longer manages AllowUsers (1.710), so remove the account's line here, so
        # a later account reusing the name does not inherit SSH access. Reload only if sshd -t passes.
        cfg=/etc/ssh/sshd_config
        if grep -qx "AllowUsers $U" "$cfg"; then
            bak=/root/sshd_config.bak-$U-$(date +%Y%m%d%H%M)
            if cp -p "$cfg" "$bak" && chmod 600 "$bak" && sed -i "/^AllowUsers $U\$/d" "$cfg" && sshd -t && systemctl reload sshd; then
                echo "SSHD=removed"
            else
                [[ -f $bak ]] && cp -p "$bak" "$cfg"
                echo "SSHD=failed"
            fi
        fi
        echo STATUS=deleted
        exit 0
    fi
    sleep 2
done
if (( rc )) || [[ $resp == *error=1* ]]; then
    echo "DETAIL=curl exit $rc, DirectAdmin said: $(echo "$resp" | head -c 300 | tr '\n&' ' ;')"
    echo STATUS=failed
else
    echo STATUS=still-deleting
fi
REMOTE
   } | ssh -o ConnectTimeout=15 keith bash -s 2>/dev/null
}

# Prints the ~/.ssh/config block for an alias, refusing anything but the plain block keith-newsite
# writes (Hostname, User and Port lines only). Argument: alias.
_stage_ssh_block() {
   local alias=$1 block
   block=$(awk -v h="Host $alias" '$0 == h { on = 1; print; next } on && (/^Host / || /^[ \t]*$/) { exit } on { print }' ~/.ssh/config)
   if [[ -z $block ]]; then
       _stage_error "No 'Host $alias' block found in ~/.ssh/config."
       return 1
   fi
   if (( $(grep -cxF "Host $alias" ~/.ssh/config) > 1 )); then
       _stage_error "~/.ssh/config has more than one 'Host $alias' block, so stagedown will not edit it." "Remove the one you do not want by hand, then run stagedown again."
       return 1
   fi
   if print -r -- "$block" | tail -n +2 | grep -qviE '^[ \t]*(Hostname|User|Port)[ \t]'; then
       _stage_error "The Host $alias block in ~/.ssh/config has extra settings, so stagedown will not edit it." "Remove it by hand, then run stagedown again."
       return 1
   fi
   print -r -- "$block"
}

# Removes an alias's block (and the blank line after it) from ~/.ssh/config, keeping a backup.
_stage_remove_ssh_block() {
   local alias=$1 cfg=~/.ssh/config
   _stage_ssh_block "$alias" >/dev/null || return 1
   cp -p "$cfg" "$cfg.stagedown-bak" && chmod 600 "$cfg.stagedown-bak" || return 1
   awk -v h="Host $alias" '
       $0 == h { skip = 1; next }
       skip && /^[ \t]*$/ { skip = 0; next }
       skip && /^Host / { skip = 0 }
       !skip' "$cfg" > "$cfg.tmp" && chmod 600 "$cfg.tmp" && mv "$cfg.tmp" "$cfg"
}

# --- Output helpers for stageup and the staging scrub -------------------------------------------
# Colours are set per call (not in global variables, which shell snapshots drop) and only when
# printing to a terminal. NO_COLOR turns them off.

# Sets B (bold), D (dim), G (green), R (red), Y (yellow), C (cyan) and N (reset) in the caller's
# local variables. Call after: local B D G R Y C N
_stage_colours() {
   if [[ -t 1 && -z $NO_COLOR ]]; then
       B=$'\e[1m' D=$'\e[2m' G=$'\e[32m' R=$'\e[31m' Y=$'\e[33m' C=$'\e[36m' N=$'\e[0m'
   else
       B='' D='' G='' R='' Y='' C='' N=''
   fi
}

# Width to draw at: the terminal's, capped at 110.
_stage_width() {
   local cols=${COLUMNS:-$(tput cols 2>/dev/null)}
   cols=${cols:-100}
   (( cols > 110 )) && cols=110
   print -r -- $cols
}

# A boxed title line. Arguments: command, what it acts on, optional tag (for example DRY RUN).
_stage_banner() {
   local B D G R Y C N; _stage_colours
   local plain="$1   $2${3:+   [$3]}" e=''
   local w=$(( ${#plain} + 4 ))
   print -r -- ""
   print -r -- "${C}╭${(l:w-2::─:)e}╮${N}"
   print -r -- "${C}│${N} ${B}$1${N}   $2${3:+   ${Y}${B}[$3]${N}} ${C}│${N}"
   print -r -- "${C}╰${(l:w-2::─:)e}╯${N}"
}

# A numbered step heading. Arguments: step, total, title, optional dim note.
_stage_step() {
   local B D G R Y C N; _stage_colours
   print -r -- ""
   print -r -- "${C}${B}[$1/$2]${N} ${B}$3${N}${4:+  ${D}$4${N}}"
}

# A plain section heading. Arguments: title, optional dim note.
_stage_heading() {
   local B D G R Y C N; _stage_colours
   print -r -- ""
   print -r -- "${B}$1${N}${2:+  ${D}$2${N}}"
}

_stage_ok()   { local B D G R Y C N; _stage_colours; print -r -- "${G}OK${N}  $1"; }
_stage_note() { local B D G R Y C N; _stage_colours; print -r -- "${D}$1${N}"; }
_stage_warn() { local B D G R Y C N; _stage_colours; print -r -- "${Y}${B}Note:${N} $1"; [[ -n $2 ]] && print -r -- "      $2"; }
_stage_error() { local B D G R Y C N; _stage_colours; print -r -- "${R}${B}Error:${N} $1" >&2; [[ -n $2 ]] && print -r -- "       $2" >&2; }

# Asks a yes/no question; returns 0 only for y.
_stage_confirm() {
   local B D G R Y C N; _stage_colours
   print -r -- ""
   local answer
   read -q "answer?${Y}${B}?${N} ${B}$1${N} [y/N] "
   local rc=$?
   print -r -- ""
   return $rc
}

# Draws a box table. Arguments: optional --header (first row is a header), then one argument per
# row with cells separated by tabs. A cell may start with g: (green), r: (red), y: (yellow),
# d: (dim) or b: (bold). Numbers are right-aligned. The last column wraps to fit the terminal.
_stage_table() {
   local B D G R Y C N; _stage_colours
   local header=0
   [[ $1 == --header ]] && { header=1; shift; }
   local -a rows widths cells seg wrapped
   rows=("$@")
   local row cell colour text line e='' top mid bot
   local -i i n ncols=0 avail first=1

   for row in "${rows[@]}"; do
       cells=("${(@ps:\t:)row}")
       (( $#cells > ncols )) && ncols=$#cells
       for (( i = 1; i <= $#cells; i++ )); do
           cell=${cells[i]#[grydb]:}
           (( ${#cell} > ${widths[i]:-0} )) && widths[i]=${#cell}
       done
   done
   avail=$(( $(_stage_width) - 4 - 3 * (ncols - 1) ))
   for (( i = 1; i < ncols; i++ )); do (( avail -= widths[i] )); done
   (( avail < 20 )) && avail=20
   (( widths[ncols] > avail )) && widths[ncols]=$avail

   for (( i = 1; i <= ncols; i++ )); do seg+=("${(l:widths[i]+2::─:)e}"); done
   top="${D}┌${(j:┬:)seg}┐${N}"
   mid="${D}├${(j:┼:)seg}┤${N}"
   bot="${D}└${(j:┴:)seg}┘${N}"

   print -r -- "$top"
   for row in "${rows[@]}"; do
       cells=("${(@ps:\t:)row}")
       local last=${cells[ncols]-} lastcolour=''
       [[ $last == [grydb]:* ]] && { lastcolour=${last[1]}; last=${last[3,-1]}; }
       wrapped=("${(@f)$(print -r -- "$last" | fold -s -w ${widths[ncols]})}")
       for (( n = 1; n <= $#wrapped; n++ )); do
           line="${D}│${N}"
           for (( i = 1; i <= ncols; i++ )); do
               colour=''
               if (( i == ncols )); then
                   cell=${wrapped[n]% }; colour=$lastcolour
               elif (( n == 1 )); then
                   cell=${cells[i]-}
                   [[ $cell == [grydb]:* ]] && { colour=${cell[1]}; cell=${cell[3,-1]}; }
               else
                   cell=''
               fi
               if [[ $cell == <-> ]]; then text=${(l:widths[i]:)cell}; else text=${(r:widths[i]:)cell}; fi
               case $colour in
                   g) text=$G$text$N ;;
                   r) text=$R$text$N ;;
                   y) text=$Y$text$N ;;
                   d) text=$D$text$N ;;
                   b) text=$B$text$N ;;
               esac
               (( header && first )) && text=$B$text$N
               line+=" $text ${D}│${N}"
           done
           print -r -- "$line"
       done
       (( header && first )) && print -r -- "$mid"
       first=0
   done
   print -r -- "$bot"
}

# Runs keith-newsite's dry run and shows its plan as a table. If its output is not in the expected
# shape it is shown as it is. Arguments: script path, then its arguments.
_stage_newsite_plan() {
   local newsite=$1; shift
   local out line row preflight=''
   local -i rc inplan=0
   local -a rows
   _stage_heading "Keith account" "planned by keith-newsite, nothing created yet"
   out=$("$newsite" --dry-run "$@" 2>&1)
   rc=$?
   if (( rc )); then
       print -r -- "$out"
       _stage_error "keith-newsite's dry run failed, so nothing was created."
       return $rc
   fi
   for line in "${(@f)out}"; do
       [[ $line == 'Server pre-flight OK:'* ]] && preflight=${line#Server pre-flight OK: }
       [[ $line == Plan ]] && { inplan=1; continue; }
       (( inplan )) || continue
       [[ -z $line ]] && break
       [[ $line =~ '^  ([A-Za-z]+( [A-Za-z]+)*)  +(.+)$' ]] || continue
       row=$(_stage_newsite_row "${match[1]}" "${match[3]% }")
       [[ -n $row ]] && rows+=("$row")
   done
   if (( ! $#rows )); then
       print -r -- "$out"
       return 0
   fi
   [[ -n $preflight ]] && _stage_ok "Free on Keith: ${preflight% are free.}"
   _stage_table "${rows[@]}"
}

# Deactivates, and with "delete" also deletes, the STAGING_PLUGINS_DELETE plugins on @stage, touching
# only those installed there, so WP-CLI has nothing to warn about. Prints the names it acted on.
# Argument: deactivate or delete.
_stage_remove_plugins() {
   local mode=$1
   local -a wanted installed active found
   wanted=(${=STAGING_PLUGINS_DELETE:-query-monitor acf-theme-code-pro wp-seopress})
   installed=(${(f)"$(wp @stage plugin list --field=name 2>/dev/null)"})
   active=(${(f)"$(wp @stage plugin list --status=active,active-network --field=name 2>/dev/null)"})
   found=(${wanted:*installed})
   (( $#found )) || return 0
   local -a to_deactivate=(${found:*active})
   (( $#to_deactivate )) && wp @stage plugin deactivate "${to_deactivate[@]}" --quiet >/dev/null 2>&1
   [[ $mode == delete ]] && wp @stage plugin delete "${found[@]}" --quiet >/dev/null 2>&1
   if [[ $mode == delete ]]; then
       print -r -- "${(j:, :)found}"
   else
       print -r -- "${(j:, :)to_deactivate}"
   fi
}

# Tidies keith-newsite's live output: drops its plan (already shown as a table, and it holds the
# key fingerprint), the pre-flight line and DirectAdmin's task log lines (all kept in its run log).
_stage_newsite_filter() {
   awk '
       /^Plan$/ { skip = 1; next }
       skip && /^[ \t]*$/ { skip = 0; next }
       skip { next }
       /^Server pre-flight OK:/ { next }
       /^[0-9][0-9][0-9][0-9]\/[0-9][0-9]\/[0-9][0-9] [0-9:]+ +info / { next }
       /^[ \t]*$/ { next }
       { print "  " $0; fflush() }'
}

# Turns one line of keith-newsite's plan into a short table row: label, value, dim detail.
# Unknown labels are shown as they are. Prints nothing for rows not worth showing.
# Arguments: label, value.
_stage_newsite_row() {
   local label=$1 value=$2 main detail=''
   local t=$'\t'
   main=${value%%  *}
   case $label in
       'DirectAdmin user')
           [[ $value =~ 'package ([^,)]+)' ]] && detail="package ${match[1]}"
           label='Account' ;;
       Domain)
           if [[ $value == *'DNS A: none'* || $value != *'DNS A:'* ]]; then
               detail='y:no DNS record yet'
           else
               detail='DNS resolves'
           fi ;;
       Database) detail='same-name database user' ;;
       PHP)
           [[ $value =~ 'php([0-9])([0-9])' ]] && main="${match[1]}.${match[2]}" ;;
       'SSH key')
           # Name the local public key by matching its fingerprint; the fingerprint itself is not shown.
           local fp=${value%% *} pub
           main='(public key not found in ~/.ssh)'
           for pub in ~/.ssh/*.pub(N); do
               if [[ $(ssh-keygen -lf "$pub" 2>/dev/null | cut -d' ' -f2) == "$fp" ]]; then
                   main="~/.ssh/${pub:t}"
                   break
               fi
           done
           detail="installed in ~/${${value##*-> }#/home/*/}" ;;
       Symlink) main="~/${value#/home/*/}"; label='Web root' ;;
       WordPress)
           main='fresh install, admin user "admin"'
           detail='hidden from search, no file editing' ;;
       Debugging)
           main='on for the install'
           detail='y:off again in step 6' ;;
       SSL) main="Let's Encrypt"; detail='requested automatically' ;;
       'Local alias') main=${value%% *}; detail='added to ~/.ssh/config' ;;
       Credentials) main="~${value#$HOME}"; detail='private file' ;;
       *) main=$value ;;
   esac
   print -r -- "d:${label}${t}b:${main}${t}${detail:-d:}"
}

# Shows what stageup does after the account exists, with the scrub counts from the local database.
# Arguments: site, SSH alias, staging host name.
_stage_plan_steps() {
   local site=$1 alias=$2 host=$3
   _stage_heading "Then on https://$host"
   _stage_table --header \
       "Step"$'\t'"What happens" \
       "1"$'\t'"Create the Keith account above" \
       "2"$'\t'"Add @stage ($alias, path www) to wp-cli.yml if it is missing" \
       "3"$'\t'"g:Block all email, copy the local database across, change $site.localhost to $host and scrub personal data (counts below)" \
       "4"$'\t'"Build the theme, then copy themes and mu-plugins" \
       "5"$'\t'"Copy plugins and uploads (form uploads, customer downloads and WooCommerce logs left out)" \
       "6"$'\t'"Staging settings, debugging off, remove ${STAGING_PLUGINS_DELETE:-dev plugins}, hide from search engines, flush permalinks, fix permissions"
   _stage_scrub_preview
}

# Final line of a dry run. Argument: what was not done.
_stage_done_dry() {
   local B D G R Y C N; _stage_colours
   print -r -- ""
   print -r -- "${Y}${B}Dry run only.${N} $1"
}

# The finished message and what to do next. Argument: staging host name.
_stage_ready() {
   local B D G R Y C N; _stage_colours
   print -r -- ""
   print -r -- "${G}${B}Staging is ready:${N} ${G}https://$1${N}"
   _stage_table --header \
       "Next time"$'\t'"Command" \
       "Code changes"$'\t'"pushstage" \
       "Database too"$'\t'"pushstage --db" \
       "Everything, with uploads"$'\t'"pushstage --all" \
       "y:Shop? Payments"$'\t'"y:Check payment settings on staging before sending the link"
}

# Prints the folder holding the staging mail blocker and scrub script (~/dotfiles/wp).
# Worked out on each call, not stored in a variable, because shell snapshots keep functions only.
_stage_wp_dir() {
   local shell_dir=$HOME/.shell-functions
   [[ -e $shell_dir ]] && print -r -- "${shell_dir:A:h}/wp" || print -r -- "$HOME/dotfiles/wp"
}

# Personal files under uploads (form uploads, customer downloads, WooCommerce logs): never sent to staging.
_stage_private_uploads() { print -r -- gravity_forms wpforms woocommerce_uploads wc-logs; }

# Stops all email on the @stage site: installs the mu-plugin and marks the site as staging, which is
# what the mu-plugin checks. Run before any real data arrives. Argument: SSH alias.
_stage_block_mail() {
   local alias=$1
   ssh "$alias" "mkdir -p ~/www/wp-content/mu-plugins" || return 1
   rsync "$(_stage_wp_dir)/dmc-staging-no-mail.php" "${alias}:~/www/wp-content/mu-plugins/" >/dev/null || return 1
   wp @stage config set WP_ENVIRONMENT_TYPE staging --quiet || return 1
}

# Blocks email on the @stage site and scrubs personal data from its database: non-admin users,
# orders and comment authors anonymised, form entries and order notes deleted, private upload folders
# removed. Run from the site root after the import and URL rewrite. Argument: SSH alias.
_stage_scrub() {
   local alias=$1 counts
   local script=$(_stage_wp_dir)/staging-scrub.php
   load_dotfiles_config 2>/dev/null || true
   _stage_block_mail "$alias" || return 1
   _stage_ok "Email blocked on staging"
   ssh "$alias" "cd ~/www/wp-content/uploads 2>/dev/null && rm -rf $(_stage_private_uploads)"
   if counts=$(wp @stage eval-file - counts < "$script" 2>/dev/null) && [[ $counts == *users$'\t'* ]]; then
       _stage_scrub_table "$counts"
   fi
   wp @stage eval-file - run "${STAGING_DOMAIN:-dmctest.com.au}" < "$script" || return 1
}

# Shows scrub counts as a table. Argument: the "counts" output of staging-scrub.php (key, tab, number).
_stage_scrub_table() {
   local -A c
   local line
   for line in "${(@f)1}"; do c[${line%%$'\t'*}]=${line#*$'\t'}; done
   _stage_table --header \
       "Personal data"$'\t'"Count"$'\t'"On staging" \
       "Non-admin users"$'\t'"${c[users]:-0}"$'\t'"y:anonymised" \
       "Orders, refunds, subscriptions"$'\t'"${c[orders]:-0}"$'\t'"y:anonymised" \
       "Comments and reviews"$'\t'"${c[comments]:-0}"$'\t'"y:author anonymised" \
       "Form entries"$'\t'"${c[entries]:-0}"$'\t'"r:deleted" \
       "Flamingo messages, contacts"$'\t'"${c[flamingo]:-0}"$'\t'"r:deleted" \
       "Order notes"$'\t'"${c[notes]:-0}"$'\t'"r:deleted" \
       "Admins"$'\t'"${c[admins]:-0}"$'\t'"g:kept as they are"
}

# Counts, in the local database, what _stage_scrub would change on staging. Changes nothing.
_stage_scrub_preview() {
   local counts
   counts=$(wp eval-file "$(_stage_wp_dir)/staging-scrub.php" counts 2>/dev/null)
   if (( $? )) || [[ $counts != *users$'\t'* ]]; then
       _stage_warn "Could not count personal data: is the local site working?"
       return 0
   fi
   _stage_heading "Personal data to scrub" "counted in the local database"
   _stage_scrub_table "$counts"
}

# Stops when wp-cli.yml already has an @stage alias pointing somewhere other than the given SSH alias.
_stage_check_wpcli_alias() {
   local alias=$1 current
   [[ -f wp-cli.yml ]] || return 0
   current=$(awk '/^@stage:/ { s = 1; next } s && /^[^ ]/ { s = 0 } s && $1 == "ssh:" { v = $2; gsub(/["\047]/, "", v); sub(/^[^@]*@/, "", v); print v; exit }' wp-cli.yml)
   if [[ -n $current && $current != "$alias" ]]; then
       _stage_error "wp-cli.yml already points @stage at '$current', not '$alias'." "Fix it, then try again."
       return 1
   fi
}

# Adds the @stage block to wp-cli.yml when it is missing.
_stage_write_wpcli_alias() {
   local alias=$1
   if grep -q '^@stage:' wp-cli.yml 2>/dev/null; then
       _stage_ok "wp-cli.yml already has @stage"
       return 0
   fi
   printf '\n@stage:\n    ssh: %s\n    path: www\n' "$alias" >> wp-cli.yml
   _stage_ok "Added @stage ($alias) to wp-cli.yml"
}

# Rsync exclusions for site code: build tooling, git data and Finder files, plus the site's own
# rsync-exclude.txt when it has one. Run from the site root. Sets reply.
_stage_code_excludes() {
   reply=(--exclude node_modules --exclude .git --exclude .DS_Store)
   [[ -f rsync-exclude.txt ]] && reply+=(--exclude-from rsync-exclude.txt)
   return 0
}

# Runs the production build (npm run build) in each of the site's own themes that has one, so staging
# gets current assets. Stops when one cannot be built: mirroring a theme with no compiled assets
# would delete staging's. Run from the site root.
_stage_build() {
   local dir REPLY
   local -a reply
   _stage_code_dirs
   for dir in $reply; do
       [[ $dir == wp-content/themes/* ]] && grep -q '"build":' "$dir/package.json" 2>/dev/null || continue
       if [[ ! -d $dir/node_modules ]]; then
           # Without git every installed theme is listed and nothing is deleted, so carry on.
           [[ $REPLY == all ]] && continue
           _stage_error "${dir:t} cannot be built: it has no node_modules. Nothing was sent." "Run npm install in $dir first."
           return 1
       fi
       if ! ( cd "$dir" && npm run build >/dev/null 2>&1 ); then
           _stage_error "The ${dir:t} build failed. Nothing was sent." "Run npm run build in $dir to see why."
           return 1
       fi
       _stage_ok "Built ${dir:t}"
   done
}

# The theme and mu-plugin folders holding the site's own code: those tracked in git or holding their
# own repository, or every one when there are none. Run from the site root.
# Sets reply (wp-content/themes/<name>) and REPLY to git or all.
_stage_code_dirs() {
   local -a repos
   REPLY=git
   repos=(wp-content/{themes,mu-plugins}/*/.git(N:h))
   reply=(${(f)"$(git -C wp-content ls-files -- themes mu-plugins 2>/dev/null | awk -F/ 'NF > 2 { print "wp-content/" $1 "/" $2 }' | sort -u)"} $repos)
   reply=(${(u)^reply}(N/))
   (( $#reply )) && return 0
   REPLY=all
   reply=(wp-content/{themes,mu-plugins}/*(N/))
}

# Copies the site's own theme and mu-plugin folders (_stage_code_dirs) to staging. Folders tracked in
# git are mirrored, so files removed locally go there too; without git nothing is deleted, as the
# folders may include themes that differ on staging. Loose mu-plugin files are copied without deleting anything, which
# keeps staging's email blocker. Run from the site root.
# Arguments: SSH alias, then -n to list what would change instead of copying.
_stage_push_code() {
   local alias=$1 dir REPLY
   local -a reply opts dirs mirror
   _stage_code_dirs; dirs=($reply)
   [[ $REPLY == git ]] && mirror=(--delete)
   _stage_code_excludes
   opts=(-az "${reply[@]}")
   [[ $2 == -n ]] && opts+=(-n -v)
   for dir in $dirs; do
       if [[ $2 == -n ]]; then
           _stage_note "${dir#wp-content/}"
           command rsync "${opts[@]}" "${mirror[@]}" "$dir/" "${alias}:~/www/$dir/" | _stage_rsync_list
           (( pipestatus[1] == 0 )) || { _stage_error "Could not compare ${dir#wp-content/} with staging."; return 1; }
       else
           command rsync "${opts[@]}" "${mirror[@]}" "$dir/" "${alias}:~/www/$dir/" >/dev/null || return 1
       fi
   done
   local -a loose=(wp-content/mu-plugins/*(N.))
   (( $#loose )) || return 0
   if [[ $2 == -n ]]; then
       _stage_note "mu-plugins (loose files)"
       command rsync "${opts[@]}" "${loose[@]}" "${alias}:~/www/wp-content/mu-plugins/" | _stage_rsync_list
       (( pipestatus[1] == 0 )) || { _stage_error "Could not compare mu-plugins with staging."; return 1; }
   else
       command rsync "${opts[@]}" "${loose[@]}" "${alias}:~/www/wp-content/mu-plugins/" >/dev/null
   fi
}

# Filters rsync -n -v output down to the files that would change, indented; says so when none would.
_stage_rsync_list() {
   awk '/^(Transfer starting|sent |total size|created directory)/ || /^[ \t]*$/ || /\/$/ { next } { n++; print "    " $0 } END { if (!n) print "    no files to send or delete" }'
}

# Copies plugins, uploads and every theme and mu-plugin folder to staging, without deleting anything
# there (parent themes come across this way). Form uploads, customer downloads and WooCommerce logs
# are left out. Run from the site root. Argument: SSH alias.
_stage_push_files() {
   local alias=$1 dir d
   local -a reply private
   _stage_code_excludes
   for dir in themes mu-plugins plugins; do
       [[ -d wp-content/$dir ]] || continue
       rsync "${reply[@]}" "wp-content/$dir/" "${alias}:~/www/wp-content/$dir/" || return 1
   done
   [[ -d wp-content/uploads ]] || return 0
   for d in ${=$(_stage_private_uploads)}; do
       private+=(--exclude "/$d/")
   done
   rsync "${private[@]}" "wp-content/uploads/" "${alias}:~/www/wp-content/uploads/"
}

# Replaces the staging database with the local one. Email is blocked before any data arrives, the
# old staging database is kept in ~/backup.sql (owner only, outside the web root), addresses change
# to the staging host and personal data is scrubbed. Dumps are removed whatever happens.
# ~/.stage-push-unfinished marks a push in progress, so a retry keeps the backup from before it.
# Run from the site root. Arguments: site folder name, SSH alias, staging host name.
_stage_push_db() {
   local site=$1 alias=$2 host=$3
   local tmp prefix imported=1
   _stage_block_mail "$alias" || return 1
   _stage_ok "Email blocked on staging"
   prefix=$(wp config get table_prefix 2>/dev/null)
   tmp=$(mktemp -d) || return 1
   {
       wp db export "$tmp/${site}.sql" --quiet &&
           command rsync -az "$tmp/${site}.sql" "${alias}":~/ &&
           { ssh "$alias" "test -e ~/.stage-push-unfinished" ||
               { wp @stage db export backup.sql --quiet && ssh "$alias" "chmod 600 ~/backup.sql && touch ~/.stage-push-unfinished" } } &&
           { [[ -z $prefix ]] || wp @stage config set table_prefix "$prefix" --quiet } &&
           wp @stage db reset --yes --quiet &&
           wp @stage db import "${site}.sql" --quiet &&
           imported=0
   } always {
       rm -rf "$tmp"
       ssh "$alias" "rm -f ~/${site}.sql"
   }
   if (( imported )); then
       _stage_error "The database copy stopped, so staging may be empty or hold real personal data." "Fix the error above and run pushstage --db again now."
       return 1
   fi
   _stage_ok "Database imported (the one it replaced is in ~/backup.sql on staging)"
   wp @stage option update blog_public 0 --quiet
   if ! { wp @stage search-replace "${site}.localhost" "$host" --all-tables --precise --quiet &&
       _stage_ok "Addresses changed to $host" && _stage_scrub "$alias" }; then
       _stage_error "Staging may hold real personal data: the scrub did not finish." "Fix the error above and run pushstage --db again now."
       return 1
   fi
   ssh "$alias" "rm -f ~/.stage-push-unfinished"
}

# Applies the staging settings: debugging off, licence keys from the environment, dev plugins
# removed, permalinks flushed, permissions fixed. Safe to run again. Argument: SSH alias.
_stage_settings() {
   local alias=$1 removed
   wp @stage config set WP_DEBUG false --raw --quiet
   wp @stage config set WP_DEBUG_LOG false --raw --quiet
   wp @stage config set WP_DEBUG_DISPLAY false --raw --quiet
   wp @stage config set JETPACK_STAGING_MODE true --raw --quiet
   wp @stage config set ACF_PRO_LICENSE "getenv('WP_ACF_PRO_LICENSE')" --raw --quiet
   wp @stage config set GOOGLE_API_KEY "getenv('WP_GOOGLE_API_KEY')" --raw --quiet
   removed=$(_stage_remove_plugins delete)
   wp @stage rewrite flush --quiet
   ssh "$alias" "cd ~/www/wp-content && find . -type d -exec chmod 755 {} + && find . -type f -exec chmod 644 {} +"
   _stage_ok "Debugging off, hidden from search engines, permissions fixed"
   _stage_ok "Plugins removed: ${removed:-none of $STAGING_PLUGINS_DELETE were installed}"
}

# Copies the whole local site to its @stage site (stageup, pushstage --all): database, code, plugins
# and uploads, then the staging settings. Run from the site root.
# Arguments: site folder name, SSH alias, staging host name, then the first step number (stageup
# shows steps 3 to 6 of 6; pushstage shows 1 to 4 of 4).
_stage_copy() {
   local site=$1 alias=$2 host=$3 n=${4:-1}
   local total=$(( n + 3 ))
   _stage_build || return 1
   _stage_step $n $total "Database" "email blocked first, then the copy and the scrub"
   _stage_push_db "$site" "$alias" "$host" || return 1
   _stage_step $(( n + 1 )) $total "Code" "themes and mu-plugins"
   _stage_push_code "$alias" || return 1
   _stage_ok "Themes and mu-plugins copied"
   _stage_step $(( n + 2 )) $total "Files" "plugins, uploads and any other themes"
   _stage_push_files "$alias" || return 1
   _stage_step $(( n + 3 )) $total "Staging settings"
   _stage_settings "$alias"
}

# Prints the branch and latest commit of the site's code, noting uncommitted changes.
# Run from the site root.
_stage_git_state() {
   local branch commit repo=wp-content
   local -a theme_repos=(wp-content/themes/*/.git(N:h))
   git -C wp-content rev-parse --git-dir >/dev/null 2>&1 || repo=${theme_repos[1]:-wp-content}
   branch=$(git -C "$repo" branch --show-current 2>/dev/null) || { print -r -- "not a git repository"; return 0; }
   commit=$(git -C "$repo" log -1 --format='%h %s' 2>/dev/null)
   print -rn -- "$branch at $commit"
   [[ -n $(git -C "$repo" status --porcelain 2>/dev/null) ]] && print -rn -- ", plus uncommitted changes"
   print
}

# Sends local changes to the site's staging copy at <site>.dmctest.com.au (made by stageup).
#
# Usage, from ~/Sites/<site> or anywhere inside it:
#   pushstage              # Builds the theme, then copies themes and mu-plugins. Never touches the database
#   pushstage --db         # Also replaces staging's database with the local one (asks first)
#   pushstage --all        # Database, code, plugins and uploads: everything stageup copies (asks first).
#                          # Also finishes a stageup that stopped after creating the account
#   pushstage --dry-run    # Shows what would change and sends nothing; add --db or --all to preview those too
#
# Ends in the folder it started in.
pushstage() {
   local db=0 all=0 dry_run=0
   local usage="Usage: pushstage [--db | --all] [--dry-run]"
   while (( $# )); do
       case $1 in
           --db) db=1 ;;
           --all) all=1; db=1 ;;
           --dry-run) dry_run=1 ;;
           -h|--help) print -r -- "$usage"; return 0 ;;
           *) _stage_error "Unknown option: $1" "$usage"; return 1 ;;
       esac
       shift
   done

   local here=$PWD site
   site=$(_stage_site_root) || return 1
   cd ~/Sites/"$site" || return 1
   {
       load_dotfiles_config 2>/dev/null || true
       local alias="${site}-s" host="${site}.${STAGING_DOMAIN:-dmctest.com.au}"
       local what="Code (themes and mu-plugins)" tag=""
       (( db )) && what="Code and database"
       (( all )) && what="Database, code, plugins and uploads"
       (( dry_run )) && tag="DRY RUN"

       _stage_banner "pushstage" "$site  ->  https://$host" "$tag"
       if [[ $(ssh -G "$alias" 2>/dev/null | awk '$1 == "hostname" { print $2 }') == "$alias" ]]; then
           _stage_error "'$alias' is not in ~/.ssh/config, so $site has no staging site." "Make one with: stageup"
           return 1
       fi
       _stage_check_wpcli_alias "$alias" || return 1
       _stage_table "d:Sending"$'\t'"$what" "d:From"$'\t'"$(_stage_git_state)"

       if (( dry_run )); then
           _stage_heading "Code files that would change" "the build runs first, so built files may differ"
           _stage_push_code "$alias" -n || return 1
           if (( db )); then
               _stage_heading "Database" "replaced; the old one kept in ~/backup.sql on staging"
               _stage_scrub_preview
           fi
           (( all )) && _stage_note "Plugins and uploads would be copied too (form uploads, customer downloads and WooCommerce logs left out)."
           _stage_done_dry "Nothing was sent."
           return 0
       fi

       if (( db )); then
           _stage_confirm "Replace the database on https://$host? Anything changed on staging is lost." || { _stage_note "Stopped. Nothing was sent."; return 1; }
       fi
       _stage_write_wpcli_alias "$alias" >/dev/null

       if (( all )); then
           _stage_copy "$site" "$alias" "$host" || return 1
       else
           _stage_build || return 1
           if (( db )); then
               _stage_push_db "$site" "$alias" "$host" || return 1
           fi
           _stage_push_code "$alias" || return 1
           _stage_ok "Themes and mu-plugins copied"
           (( db )) && _stage_settings "$alias"
       fi
       wp @stage cache flush --quiet 2>/dev/null
       _stage_ok "Staging updated: https://$host"
   } always {
       cd "$here"
   }
}

# Deploys the current theme to a specified remote server, either staging or production.
#
# Options:
#   -auto   : Automatically determine the theme directory and SSH alias based on the current working directory.
#   -target : Specify the deployment target, either 'staging' (default) or 'production'.
#
# Examples:
#   depto                           # Deploy to staging, prompts for SSH alias and theme
#   depto -auto                     # Auto-deploy current theme to staging
#   depto -target staging           # Deploy to staging, prompts for SSH alias and theme
#   depto -auto -target production  # Auto-deploy current theme to production
#
# The function uses rsync to transfer theme files to the specified remote server.
# If -auto is not used, the user is prompted to enter the SSH alias and theme directory.
depto() {
   auto=false
   target="staging"  # Default to staging

   while [ "$1" != "" ]; do
       case $1 in
           -auto )    auto=true
                     shift
                     ;;
           -target ) shift
                    if [ "production" = "$1" ]; then
                        target="production"
                    elif [ "staging" = "$1" ]; then
                        target="staging"
                    else
                        echo "Error: -target must be either 'staging' or 'production'"
                        return 1
                    fi
                    shift
                    ;;
           * )       shift
                    ;;
       esac
   done

   env_suffix="-s"
   if [ "production" = "$target" ]; then
       env_suffix="-l"
   fi

   if [ true = "$auto" ]; then
       current_dir=$(pwd)
       theme=$(basename "$current_dir")
       sshalias="${theme}${env_suffix}"
   else
       echo "ssh alias to deploy to eg street${env_suffix}"
       read sshalias
       echo "$sshalias is the alias"
       echo "theme directory eg street"
       read theme
       echo "$theme is the theme"
   fi

   rsync -avzW --progress dist *.php blocks acf-json lib page-templates post-types taxonomies template-parts wp-cli woocommerce "$sshalias":~/www/wp-content/themes/"$theme"
   rsync -avzW --progress source/php "$sshalias":~/www/wp-content/themes/"$theme"/source
   rsync -avzW --progress source/images "$sshalias":~/www/wp-content/themes/"$theme"/source
   rsync -avzW --progress vendor/autoload.php "$sshalias":~/www/wp-content/themes/"$theme"/vendor
   rsync -avzW --progress vendor/composer "$sshalias":~/www/wp-content/themes/"$theme"/vendor
}
