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
# • stageup [--dry-run] [--copy-only] [--user NAME] - Create a staging site on Keith and copy the local site to it
#   Features:
#   - Runs the keith-newsite dry run, asks for confirmation, then creates the account, database,
#     SSH alias and WordPress install (DNS is covered by the *.dmctest.com.au wildcard)
#   - Adds @stage to wp-cli.yml, copies the database (URLs rewritten) and wp-content including uploads
#   - Blocks all email (dmc-staging-no-mail mu-plugin) and scrubs personal data: non-admin users and
#     WooCommerce orders anonymised, Gravity Forms, Flamingo and WPForms entries deleted
#   - Applies staging settings, removes dev plugins, discourages search engines, prints the link
#   - --copy-only finishes a run that stopped after the account was created
#   - Afterwards, pushstage updates the staging database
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
#   stageup --copy-only      # Staging account already exists (an earlier run stopped part way): copy only
#
# The Keith username is the site folder name, or <site>stg when the live site (<site>-l) is on Keith,
# because the live account already owns the bare name. The address is always <site>.dmctest.com.au.
#
# DNS needs no step: *.dmctest.com.au is a proxied wildcard pointing at Keith (added 5 December 2026).
# The Keith account, database, PHP, SSH key, ~/.ssh/config alias and WordPress install come from the
# keith-newsite skill script, which also writes wp-config.php, so no credentials are asked for here.
# After this, `pushstage` updates the staging database as before.
stageup() {
   local dry_run=0 copy_only=0 user=""
   local usage="Usage: stageup [--dry-run] [--copy-only] [--user <keith-username>]"
   while (( $# )); do
       case $1 in
           --dry-run) dry_run=1 ;;
           --copy-only) copy_only=1 ;;
           --user)
               if (( $# < 2 )) || [[ $2 == -* ]]; then
                   echo "Error: --user needs a name. $usage"
                   return 1
               fi
               shift; user=$1 ;;
           -h|--help) echo "$usage"; return 0 ;;
           *) echo "Unknown option: $1"; return 1 ;;
       esac
       shift
   done

   # Work from the site root, even when started in the theme folder.
   local site=${${PWD%%/wp-content*}##*/}
   cd ~/Sites/"$site" || return 1
   if [[ ! -f wp-config.php ]]; then
       echo "Error: no wp-config.php in ~/Sites/$site."
       return 1
   fi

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

   # Finish an earlier run that created the account but stopped before or during the copy.
   if (( copy_only )); then
       if [[ $(ssh -G "$alias" 2>/dev/null | awk '$1 == "hostname" { print $2 }') == "$alias" ]]; then
           echo "Error: '$alias' is not in ~/.ssh/config, so there is no staging account to copy to. Run stageup without --copy-only."
           return 1
       fi
       _stage_check_wpcli_alias "$alias" || return 1
       if (( dry_run )); then
           echo "Would copy $site to https://$domain ($alias), block email and scrub:"
           _stage_scrub_preview
           echo "Dry run only: nothing was copied."
           return 0
       fi
       if ! read -q "?Copy $site to https://$domain, replacing its database? [y/N] "; then
           echo
           echo "Stopped. Nothing was copied."
           return 1
       fi
       echo
       _stage_write_wpcli_alias "$alias"
       _stage_copy "$site" "$alias" "$domain" || return 1
       echo
       echo "Staging is ready: https://$domain"
       return 0
   fi

   if [[ ! $user =~ '^[a-z][a-z0-9]{2,15}$' ]]; then
       echo "Error: Keith username '$user' must be 3-16 lowercase letters or digits, starting with a letter."
       echo "Pass a shorter one with: stageup --user <name>"
       return 1
   fi

   if [[ ! -x $newsite ]]; then
       echo "Error: keith-newsite script not found at $newsite."
       return 1
   fi
   if [[ $(ssh -G "$alias" 2>/dev/null | awk '$1 == "hostname" { print $2 }') != "$alias" ]]; then
       echo "Staging already exists: '$alias' is in ~/.ssh/config. Use pushstage to update the database,"
       echo "or stageup --copy-only if an earlier stageup stopped before copying the site."
       return 1
   fi
   _stage_check_wpcli_alias "$alias" || return 1

   if (( dry_run )); then
       "$newsite" --dry-run --alias "$alias" "$user" "$domain" || return 1
       echo
       echo "Then, on https://$domain:"
       echo "  1. Add @stage ($alias, path www) to wp-cli.yml if missing."
       echo "  2. Block all email, export the local database, import it on staging, replace ${site}.localhost with $domain."
       echo "  3. Scrub personal data. From the local database:"
       _stage_scrub_preview
       echo "  4. Copy themes, mu-plugins, plugins and uploads."
       echo "  5. Staging settings, remove dev plugins (${STAGING_PLUGINS_DELETE}), discourage search engines, flush permalinks, fix permissions."
       echo "Dry run only: nothing was created or copied."
       return 0
   fi

   "$newsite" --dry-run --alias "$alias" "$user" "$domain" || return 1
   echo
   if ! read -q "?Create $domain on Keith and copy $site to it? [y/N] "; then
       echo
       echo "Stopped. Nothing was created."
       return 1
   fi
   echo

   if ! "$newsite" --alias "$alias" "$user" "$domain"; then
       echo "keith-newsite stopped. If the account was created, finish with: stageup --copy-only"
       return 1
   fi
   _stage_write_wpcli_alias "$alias"
   if ! _stage_copy "$site" "$alias" "$domain"; then
       echo "The copy stopped. Fix the error above, then run: stageup --copy-only"
       return 1
   fi

   echo
   echo "Staging is ready: https://$domain"
   echo "Update it later with: pushstage"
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

# Blocks email on the @stage site and scrubs personal data from its database: non-admin users and
# WooCommerce orders anonymised, form entries deleted. Run from the site root after the import and
# URL rewrite. Argument: SSH alias.
_stage_scrub() {
   local alias=$1
   load_dotfiles_config 2>/dev/null || true
   echo "Blocking email and scrubbing personal data on staging..."
   _stage_block_mail "$alias" || return 1
   ssh "$alias" "cd ~/www/wp-content/uploads 2>/dev/null && rm -rf $(_stage_private_uploads)"
   wp @stage eval-file - run "${STAGING_DOMAIN:-dmctest.com.au}" < "$(_stage_wp_dir)/staging-scrub.php"
}

# Counts, in the local database, what _stage_scrub would change on staging. Changes nothing.
_stage_scrub_preview() {
   wp eval-file "$(_stage_wp_dir)/staging-scrub.php" dry 2>/dev/null || echo "  (could not count: is the local site working?)"
}

# Stops when wp-cli.yml already has an @stage alias pointing somewhere other than the given SSH alias.
_stage_check_wpcli_alias() {
   local alias=$1 current
   [[ -f wp-cli.yml ]] || return 0
   current=$(awk '/^@stage:/ { s = 1; next } s && /^[^ ]/ { s = 0 } s && $1 == "ssh:" { v = $2; gsub(/["\047]/, "", v); sub(/^[^@]*@/, "", v); print v; exit }' wp-cli.yml)
   if [[ -n $current && $current != "$alias" ]]; then
       echo "Error: wp-cli.yml already points @stage at '$current', not '$alias'. Fix it before running stageup."
       return 1
   fi
}

# Adds the @stage block to wp-cli.yml when it is missing.
_stage_write_wpcli_alias() {
   local alias=$1
   grep -q '^@stage:' wp-cli.yml 2>/dev/null && return 0
   printf '\n@stage:\n    ssh: %s\n    path: www\n' "$alias" >> wp-cli.yml
   echo "Added @stage to wp-cli.yml."
}

# Copies the local site to its @stage site and applies the staging settings. Run from the site root.
# Arguments: site folder name, SSH alias, staging host name.
_stage_copy() {
   local site=$1 alias=$2 host=$3
   local tmp dir
   local code_excludes=(--exclude node_modules --exclude .git --exclude .DS_Store)
   [[ -f rsync-exclude.txt ]] && code_excludes+=(--exclude-from rsync-exclude.txt)

   # Email is blocked before any real data arrives.
   _stage_block_mail "$alias" || return 1

   echo "Copying the database..."
   local prefix imported=1
   prefix=$(wp config get table_prefix 2>/dev/null)
   tmp=$(mktemp -d) || return 1
   {
       wp db export "$tmp/${site}.sql" --quiet &&
           rsync "$tmp/${site}.sql" "${alias}":~/ >/dev/null &&
           # Match the local table prefix, and empty the staging database so only the local tables remain.
           { [[ -z $prefix ]] || wp @stage config set table_prefix "$prefix" --quiet; } &&
           wp @stage db reset --yes --quiet &&
           wp @stage db import "${site}.sql" &&
           imported=0
   } always {
       # The dump holds client data, so it is removed here and on the server whatever happened.
       rm -rf "$tmp"
       ssh "$alias" "rm -f ~/${site}.sql"
   }
   (( imported == 0 )) || return 1
   # Hide the site from search engines straight away, in case a later step fails.
   wp @stage option update blog_public 0 --quiet
   wp @stage search-replace "${site}.localhost" "$host" --all-tables --precise --quiet || return 1
   _stage_scrub "$alias" || return 1

   echo "Copying wp-content..."
   ssh "$alias" "mkdir -p ~/www/wp-content"
   for dir in themes mu-plugins plugins; do
       [[ -d wp-content/$dir ]] || continue
       rsync "${code_excludes[@]}" "wp-content/$dir/" "${alias}:~/www/wp-content/$dir/" || return 1
   done
   if [[ -d wp-content/uploads ]]; then
       local private=() d
       for d in ${=$(_stage_private_uploads)}; do private+=(--exclude "/$d/"); done
       rsync "${private[@]}" "wp-content/uploads/" "${alias}:~/www/wp-content/uploads/" || return 1
   fi

   echo "Applying staging settings..."
   # keith-newsite turns debugging on for staging domains; the log would sit in public wp-content.
   wp @stage config set WP_DEBUG false --raw --quiet
   wp @stage config set WP_DEBUG_LOG false --raw --quiet
   wp @stage config set WP_DEBUG_DISPLAY false --raw --quiet
   wp @stage config set JETPACK_STAGING_MODE true --raw --quiet
   wp @stage config set ACF_PRO_LICENSE "getenv('WP_ACF_PRO_LICENSE')" --raw --quiet
   wp @stage config set GOOGLE_API_KEY "getenv('WP_GOOGLE_API_KEY')" --raw --quiet
   # The list is split into separate plugin names with ${=...}; zsh does not split unquoted variables.
   wp @stage plugin deactivate ${=STAGING_PLUGINS_DELETE} 2>/dev/null
   wp @stage plugin delete ${=STAGING_PLUGINS_DELETE} 2>/dev/null
   wp @stage rewrite flush --quiet
   ssh "$alias" "cd ~/www/wp-content && find . -type d -exec chmod 755 {} + && find . -type f -exec chmod 644 {} +"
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
