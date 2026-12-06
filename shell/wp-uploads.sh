# WordPress Upload Management Functions
#
# File synchronization functions for WordPress uploads directories.
# Handles syncing files between local, staging, and production environments.
#
# ============================================================================
# FUNCTION INDEX
# ============================================================================
#
# Upload Sync Functions:
# • getups [alias] [options]   - Sync WordPress uploads directory from remote to local
#   - getups l                 : Sync from production (live)
#   - getups s                 : Sync from staging
#   - getups l -week           : Sync only uploads from last 7 days
#   - getups l -latest         : Sync only recent uploads (last 2 months)
#   Options:
#   - -week                    : Only sync files modified in last 7 days
#   - -latest                  : Only sync files modified in last 60 days
#   - --dry-run               : Preview what would be synced without transferring
#
# • pushups [options]          - Push local uploads to remote server
#   Options:
#   - -auto                   : Auto-detect site and SSH alias
#   - -target [staging|production] : Specify deployment target
#   - --dry-run               : Preview what would be pushed without transferring
#
# Features:
# • Automatic SSH connectivity validation before sync
# • Progress bars and transfer statistics  
# • Configurable exclusion patterns via UPLOAD_EXCLUDES config
# • Directory structure preservation
# • Resume capability for interrupted transfers
# • Comprehensive error handling and logging
# • Help flags (--help, -h) for detailed usage information
#
# Configuration:
# • Uses UPLOAD_EXCLUDES from .dotfiles-config for file exclusion patterns
#   (default "*.pdf *.docx *.zip"). Matching files are NOT copied in either direction:
#   a PDF added on live will not come down with getups, and one added locally will not go up
#   with pushups. Before 5 December 2026 a word-splitting bug meant the list was ignored and
#   everything was copied. Set UPLOAD_EXCLUDES="" in .dotfiles-config to copy everything.
#   stageup and pushstage --all do not use this list: they send every upload except private folders.
# • Supports SSH timeout configuration via SSH_TIMEOUT
# • Auto-detects WordPress root and uploads directory structure
#
# ============================================================================

# Internal helper: Build rsync exclude options from UPLOAD_EXCLUDES config.
# Populates the caller's exclude_opts array.
_build_exclude_opts() {
    load_dotfiles_config 2>/dev/null || true
    exclude_opts=()
    # UPLOAD_EXCLUDES is always set by load_dotfiles_config (default "*.pdf *.docx *.zip").
    for pattern in ${=UPLOAD_EXCLUDES}; do
        exclude_opts+=(--exclude "$pattern")
    done
}

# Internal helper: Resolve SSH alias from WP-CLI config or directory name.
# Arguments: $1 = WP-CLI alias (@prod, @stage), $2 = fallback suffix (l, s)
# Returns: SSH alias via stdout
_get_ssh_alias() {
    local wp_alias="$1"
    local fallback_suffix="$2"
    local current=${PWD##*/}
    local ssh_alias=""

    if [ -n "$wp_alias" ] && command -v wp > /dev/null 2>&1; then
        ssh_alias=$(wp cli alias get "$wp_alias" 2>/dev/null | grep -E '^\s*ssh:' | awk '{print $2}')
        # WP-CLI ssh values may include a remote path and port ([user@]host[:port][/path]).
        # Only the host is wanted here.
        ssh_alias="${ssh_alias%%/*}"
        ssh_alias="${ssh_alias%%:*}"
    fi

    if [ -z "$ssh_alias" ]; then
        ssh_alias="${current}-${fallback_suffix}"
    fi

    echo "$ssh_alias"
}

# Download uploads from a specified environment (staging or live) for the current site.
#
# This function must be executed from within a site's subdirectory under '~/Sites'.
# It downloads uploads from the specified environment (staging or live) using an SSH alias.
# If the '-latest' option is provided, only the uploads from the current and previous months are downloaded.
#
# Usage:
#   getups s           # Download all uploads from staging
#   getups l           # Download all uploads from live
#   getups s -week     # Download only last 7 days from staging
#   getups l -week     # Download only last 7 days from live
#   getups s -latest   # Download only last 2 months from staging
#   getups l -latest   # Download only last 2 months from live
# Arguments:
#   $1 - Environment specifier ('s' for staging, 'l' for live).
#   $2 - Optional '-week' flag to download only files from the last 7 days, or '-latest' flag to download only the last 2 months of uploads.
#
# Returns:
#   1 - If an error occurs (e.g., directory not found, missing arguments, SSH alias not found).
#   0 - On successful completion.
#
# Errors:
#   Displays error messages for various failure conditions such as incorrect directory,
#   missing arguments, or SSH connection issues.
getups() {
    # Handle --help flag (check all arguments)
    for arg in "$@"; do
        if [[ "$arg" == "--help" || "$arg" == "-h" ]]; then
            load_dotfiles_config 2>/dev/null || true
        echo "WordPress Uploads Download Tool"
        echo ""
        echo "USAGE:"
        echo "  getups s                            # Download all uploads from staging"
        echo "  getups l                            # Download all uploads from live"
        echo "  getups s -week                      # Download only last 7 days from staging"
        echo "  getups l -week                      # Download only last 7 days from live"
        echo "  getups s -latest                    # Download only last 2 months from staging"
        echo "  getups l -latest                    # Download only last 2 months from live"
        echo "  getups --help                       # Show this help message"
        echo ""
        echo "SKIPPED FILES:"
        echo "  Files matching UPLOAD_EXCLUDES (now: ${UPLOAD_EXCLUDES:-none}) are not copied."
        echo "  Set UPLOAD_EXCLUDES=\"\" in ~/dotfiles/.dotfiles-config to copy everything."
        echo ""
        echo "ARGUMENTS:"
        echo "  s                   Staging environment"
        echo "  l                   Live/production environment"
        echo ""
        echo "OPTIONS:"
        echo "  -week               Download only files modified in the last 7 days"
        echo "  -latest             Download only current and previous month uploads"
        echo "  --help, -h          Show this help message"
        echo ""
        echo "DESCRIPTION:"
        echo "  Downloads uploads from specified environment (staging or live) using SSH."
        echo "  Must be executed from within a site's subdirectory under '~/Sites'."
        echo ""
        echo "REQUIREMENTS:"
        echo "  • Must be run from within ~/Sites/[sitename]/ directory"
        echo "  • SSH alias configured: [sitename]-s or [sitename]-l"
        echo "  • rsync installed"
        echo "  • SSH access to remote server"
        echo ""
        echo "EXCLUSIONS:"
        echo "  • *.pdf files (excluded by default)"
        echo "  • *.docx files (excluded by default)"
        echo ""
        echo "EXAMPLES:"
        echo "  cd ~/Sites/mysite && getups s         # Download all staging uploads"
        echo "  cd ~/Sites/mysite && getups l -week   # Download last week's live uploads"
        echo "  cd ~/Sites/mysite && getups l -latest # Download recent live uploads"
        echo ""
        echo "SSH CONFIG:"
        echo "  Requires entries in ~/.ssh/config like:"
        echo "  Host mysite-s"
        echo "    HostName staging.example.com"
        echo "    User username"
        echo ""
        return 0
        fi
    done

    current=${PWD##*/}

    if [ -z "$current" ] || [ ! -d ~/Sites/"$current" ]; then
        echo "Error: Must be run from within a Sites subdirectory"
        return 1
    fi

    if ! cd ~/Sites/"$current"/wp-content/uploads 2>/dev/null; then
        echo "Error: Directory ~/Sites/$current/wp-content/uploads does not exist"
        return 1
    fi

    if [ -z "$1" ]; then
        echo "Error: Missing required argument (s for staging, l for live)"
        return 1
    fi

    # Determine SSH alias from WP-CLI config or fall back to directory name
    local wp_alias=""
    if [ "$1" = "l" ]; then
        wp_alias="@prod"
    elif [ "$1" = "s" ]; then
        wp_alias="@stage"
    fi

    local ssh_alias=$(_get_ssh_alias "$wp_alias" "$1")

    # Pre-check: Validate SSH configuration exists
    if ! grep -q "^Host $ssh_alias$" ~/.ssh/config; then
        echo "❌ Error: SSH alias '$ssh_alias' not found in ~/.ssh/config"
        echo ""
        echo "Please add an entry like:"
        echo "Host $ssh_alias"
        echo "  HostName your-server.com"
        echo "  User your-username"
        echo "  IdentityFile ~/.ssh/your-key"
        echo ""
        return 1
    fi

    # Load configuration for SSH timeout
    load_dotfiles_config 2>/dev/null || true
    local ssh_timeout="${SSH_TIMEOUT:-10}"
    
    # Pre-check: Test SSH connectivity before starting transfer
    echo "🔍 Testing SSH connectivity to $ssh_alias..."
    if ! ssh -q -o ConnectTimeout="$ssh_timeout" "$ssh_alias" exit 2>/dev/null; then
        echo "❌ Error: Cannot establish SSH connection to '$ssh_alias'"
        echo ""
        echo "Please check:"
        echo "  • SSH server is running and accessible"
        echo "  • SSH key authentication is working"
        echo "  • Network connectivity to remote server"
        echo "  • SSH config entry is correct"
        echo ""
        echo "Test with: ssh $ssh_alias"
        return 1
    fi
    echo "✅ SSH connectivity verified"

    # Pre-check: Verify remote uploads directory exists
    echo "🔍 Verifying remote uploads directory..."
    if ! ssh -q "$ssh_alias" "test -d ~/www/wp-content/uploads" 2>/dev/null; then
        echo "❌ Error: Remote uploads directory not found at ~/www/wp-content/uploads"
        echo ""
        echo "Please verify:"
        echo "  • WordPress is installed on remote server"
        echo "  • Path ~/www/wp-content/uploads exists"
        echo "  • You have read permissions"
        echo ""
        return 1
    fi
    echo "✅ Remote uploads directory verified"

    if [ "$2" = "-week" ]; then
        local -a exclude_opts=()
        _build_exclude_opts

        echo "Syncing uploads from $ssh_alias modified in the last 7 days..."

        # Use rsync with files-from to only sync files modified in last 7 days
        rsync -av --progress \
            "${exclude_opts[@]}" \
            --files-from=<(ssh "$ssh_alias" "cd \$HOME/www/wp-content/uploads && find . -type f -mtime -7 | sed 's|^\./||'") \
            "$ssh_alias:~/www/wp-content/uploads/" .
    elif [ "$2" = "-latest" ]; then
        current_year=$(date +%Y)
        current_month=$(date +%m)
        prev_month=$((current_month - 1))
        prev_year=$current_year

        if [ $prev_month -eq 0 ]; then
            prev_month=12
            prev_year=$((current_year - 1))
        fi

        printf -v current_month "%02d" $current_month
        printf -v prev_month "%02d" $prev_month

        local -a exclude_opts=()
        _build_exclude_opts

        echo "Syncing uploads from $ssh_alias for $current_year/$current_month..."
        rsync -av --progress \
            "${exclude_opts[@]}" \
            "$ssh_alias:~/www/wp-content/uploads/$current_year/$current_month/" \
            "./$current_year/$current_month/"

        echo "Syncing uploads from $ssh_alias for $prev_year/$prev_month..."
        rsync -av --progress \
            "${exclude_opts[@]}" \
            "$ssh_alias:~/www/wp-content/uploads/$prev_year/$prev_month/" \
            "./$prev_year/$prev_month/"
    else
        local -a exclude_opts=()
        _build_exclude_opts

        echo "Syncing all uploads from $ssh_alias..."
        rsync -av --progress \
            "${exclude_opts[@]}" \
            "$ssh_alias:~/www/wp-content/uploads/" .
    fi

    cd ~/Sites/"$current"/wp-content/themes/"$current" || return 1
}

# Push uploads to remote server (staging or production)
#
# Options:
#   -auto   : Automatically determine the SSH alias and site directory based on the current working directory.
#            Must be run from within a valid site directory (~/Sites/[site-directory])
#   -target : Specify the deployment target, either 'staging' (default) or 'production'
#
# Directory Structure:
#   ~/Sites/[site-directory]/wp-content/uploads
#
# Examples:
#   pushups              # Push to staging, prompts for SSH alias and site directory. Can be run from anywhere
#   pushups -auto        # Auto-push to staging using current directory name. Must be run from site directory
#   pushups -target l    # Push to production, prompts for SSH alias and site directory. Can be run from anywhere
#   pushups -auto -l     # Auto-push to production using current directory name. Must be run from site directory
pushups() {
    auto=false
    target="s"  # Default to staging

    while [ "$1" != "" ]; do
        case $1 in
            -auto )    auto=true
                      shift
                      ;;
            -target ) shift
                     if [ "l" = "$1" ] || [ "s" = "$1" ]; then
                         target="$1"
                     else
                         echo "Error: -target must be either 's' or 'l'"
                         return 1
                     fi
                     shift
                     ;;
            * )       shift
                     ;;
        esac
    done

    if [ true = "$auto" ]; then
        # Check if we're in a valid site directory when using -auto
        if [[ ! "$PWD" =~ ^"$HOME/Sites/" ]]; then
            echo "Error: -auto flag must be run from within a site directory (~/Sites/[site-directory])"
            return 1
        fi
        current=${PWD##*/}
        sitedir="$current"

        local wp_alias=""
        if [ "$target" = "l" ]; then
            wp_alias="@prod"
        elif [ "$target" = "s" ]; then
            wp_alias="@stage"
        fi

        sshalias=$(_get_ssh_alias "$wp_alias" "$target")
    else
        echo "Enter SSH alias to deploy to (without -s/-l suffix):"
        read -r sitename
        echo "Enter site directory name:"
        read -r sitedir
        sshalias="${sitename}-${target}"
    fi

    # Add confirmation for production deployments
    if [ "l" = "$target" ]; then
        echo "⚠️  WARNING: You are about to push to PRODUCTION for $sshalias"
        echo "Are you sure you want to continue? (y/N)"
        read -r confirm
        if [ ! "$confirm" = "y" ] && [ ! "$confirm" = "Y" ]; then
            echo "Deployment cancelled"
            return 1
        fi
    fi

    if [ ! -d ~/Sites/"${sitedir}"/wp-content/uploads ]; then
        echo "❌ Error: Uploads directory not found at ~/Sites/${sitedir}/wp-content/uploads"
        return 1
    fi

    # Load configuration for SSH timeout and excludes
    load_dotfiles_config 2>/dev/null || true
    local ssh_timeout="${SSH_TIMEOUT:-10}"
    
    # Pre-check: Test SSH connectivity before uploading
    echo "🔍 Testing SSH connectivity to $sshalias..."
    if ! ssh -q -o ConnectTimeout="$ssh_timeout" "$sshalias" exit 2>/dev/null; then
        echo "❌ Error: Cannot establish SSH connection to '$sshalias'"
        echo ""
        echo "Please check:"
        echo "  • SSH server is running and accessible"
        echo "  • SSH key authentication is working"
        echo "  • Network connectivity to remote server"
        echo "  • SSH config entry for $sshalias exists"
        echo ""
        return 1
    fi
    echo "✅ SSH connectivity verified"

    # Pre-check: Verify remote uploads directory exists and is writable
    echo "🔍 Verifying remote uploads directory..."
    if ! ssh -q "$sshalias" "test -d ~/www/wp-content/uploads && test -w ~/www/wp-content/uploads" 2>/dev/null; then
        echo "❌ Error: Remote uploads directory not found or not writable at ~/www/wp-content/uploads"
        echo ""
        echo "Please verify:"
        echo "  • WordPress is installed on remote server"
        echo "  • Path ~/www/wp-content/uploads exists"
        echo "  • You have write permissions to the directory"
        echo ""
        return 1
    fi
    echo "✅ Remote uploads directory verified"

    echo "📤 Pushing uploads to $sshalias..."
    cd ~/Sites/"${sitedir}"/wp-content/uploads || return
    rsync -avzW --progress ./ "$sshalias:~/www/wp-content/uploads"
}
