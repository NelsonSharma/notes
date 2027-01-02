#!/bin/bash

SCRIPT_NAME="${BASH_SOURCE##*/}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" || exit 1
DATA_DIR="data"
TEMP_DIR="temp"
MIME_LINK="mime.types"
NGINX_CONF="nginx.conf"
HTML_FILE="main.html"
PASSWD_FILE="passwd.ht"
SETTINGS="settings.json"
DEFAULT_BRAND="Notes"
DEFAULT_ICON="📝"
DEFAULT_THEME="light"
DEFAULT_SORT="modified-desc"
SERVER_KEY="server.key"
SERVER_CRT="server.crt"
TAR_NAME="backup.tar.gz"
printf -v INVOKE '%q' "./$SCRIPT_NAME"

# Colours for interactive terminals only.
GREEN= RED= YELLOW= CYAN= RESET=
if [[ -t 1 && -n "${TERM:-}" && "$TERM" != dumb && -z "${NO_COLOR+x}" ]]; then
    GREEN=$'\033[32m'; RED=$'\033[31m'; YELLOW=$'\033[33m'
    CYAN=$'\033[36m'; RESET=$'\033[0m'
fi
heading() { printf '\n%sNOTES | %s%s\n\n' "$CYAN" "$*" "$RESET"; }
ok()      { printf '%s[OK]%s %s\n' "$GREEN" "$RESET" "$*"; }
info()    { printf '[INFO] %s\n' "$*"; }
warn()    { printf '%s[WARN]%s %s\n' "$YELLOW" "$RESET" "$*" >&2; }
fail()    { printf '%s[ERROR]%s %s\n' "$RED" "$RESET" "$*" >&2; exit 1; }
prompt()  { printf '%s[?]%s %s\n' "$CYAN" "$RESET" "$*"; read -r choice || fail 'Input interrupted or closed.'; }
require() { command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"; }

checkhtml() {
    [[ -f "$SCRIPT_DIR/$HTML_FILE" && -r "$SCRIPT_DIR/$HTML_FILE" ]] || fail "Missing or unreadable $HTML_FILE"
}

checkconf() {
    [[ -f "$SCRIPT_DIR/$NGINX_CONF" && -r "$SCRIPT_DIR/$NGINX_CONF" ]] || fail "Missing or unreadable $NGINX_CONF. Run $INVOKE setup first."
}

checkinstall() {
    if [[ ! -f "$SCRIPT_DIR/$MIME_LINK" ]]; then
        local build mime_path
        build=$(nginx -V 2>&1) || fail 'Could not read Nginx build options.'
        mime_path=$(printf '%s\n' "$build" | sed -n 's/.*--conf-path=\([^ ]*\/\)nginx\.conf.*/\1mime.types/p')
        [[ -n "$mime_path" ]] || fail 'Could not locate mime.types. Place it in the application directory.'
        [[ -f "$mime_path" && -r "$mime_path" ]] || fail "Missing or unreadable MIME file: $mime_path"
        ln -s -- "$mime_path" "$SCRIPT_DIR/$MIME_LINK" || fail 'Could not create MIME symlink.'
    fi
    [[ -r "$SCRIPT_DIR/$MIME_LINK" ]] || fail 'mime.types is not readable.'
    mkdir -p -- "$SCRIPT_DIR/$DATA_DIR" "$SCRIPT_DIR/$TEMP_DIR" || fail "Could not create required directories."
}

json_string() {
    local value=$1 code character escaped
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    for ((code=1; code<32; code++)); do
        printf -v escaped '\\u%04x' "$code"
        printf -v character '%b' "$escaped"
        value=${value//"$character"/"$escaped"}
    done
    printf '"%s"' "$value"
}

setup() {
    heading 'Setup'
    warn "Setup replaces $NGINX_CONF and $SETTINGS. Existing credentials may be deleted or overwritten."
    warn 'If setup fails or is interrupted, rerun setup. No automatic recovery is performed.'
    prompt 'Press Enter to continue setup, otherwise abort.'
    if [[ -n "$choice" ]]; then info 'Setup cancelled.'; exit 0; fi

    # Start a fresh configuration immediately after confirmation.
    : > "$SCRIPT_DIR/$NGINX_CONF" || fail "Could not clear $NGINX_CONF"
    prompt 'Press Enter to remove existing password and certificates, otherwise keep/overwrite.'
    if [[ -z "$choice" ]]; then
        rm -f -- "$SCRIPT_DIR/$SERVER_KEY" "$SCRIPT_DIR/$SERVER_CRT" "$SCRIPT_DIR/$PASSWD_FILE" || fail 'Could not remove existing credentials.'
    fi

    local LISTEN_ADDRESS LISTEN_PORT=8080
    prompt 'Press Enter to listen on all interfaces, otherwise localhost only.'
    if [[ -z "$choice" ]]; then LISTEN_ADDRESS="0.0.0.0"; else LISTEN_ADDRESS="127.0.0.1"; fi
    prompt "Press Enter to use default port $LISTEN_PORT, otherwise specify the port."
    if [[ -n "$choice" ]]; then
        [[ "$choice" =~ ^0*([1-9][0-9]{0,4})$ ]] || fail 'Port must be an integer from 1 to 65535.'
        LISTEN_PORT="${BASH_REMATCH[1]}"
        (( LISTEN_PORT <= 65535 )) || fail 'Port must be an integer from 1 to 65535.'
    fi

    # Write the actual configuration directly. Nginx validates it on start or test.
    cat >> "$SCRIPT_DIR/$NGINX_CONF" <<EOF || fail "Could not write $NGINX_CONF"
worker_processes auto;
pid nginx.pid;
lock_file nginx.lock;
error_log error.log warn;

events {
    worker_connections 1024;
}

http {
    include mime.types;
    default_type application/octet-stream;
    access_log access.log;
    sendfile on;
    keepalive_timeout 65;

    # Treat user documents as passive content when opened directly.
    map \$uri \$document_policy {
        default "";
        ~*\\.(html?|xhtml|svgz?|xml|xsl)\$ "sandbox; script-src 'none'; object-src 'none'; base-uri 'none'";
    }

    ## bucket-size
    types_hash_max_size 2048;
    types_hash_bucket_size 128;

    ## WebSocket upgrades (future use)
    #map \$http_upgrade \$connection_upgrade {
    #    default upgrade;
    #    ''      close;
    #}

    ## Use one local temporary directory for all Nginx runtime paths.
    client_body_temp_path $TEMP_DIR;
    proxy_temp_path $TEMP_DIR;
    fastcgi_temp_path $TEMP_DIR;
    uwsgi_temp_path $TEMP_DIR;
    scgi_temp_path $TEMP_DIR;

    server {
        server_name _;
        absolute_redirect off;
EOF

    prompt 'Press Enter to continue with HTTP, otherwise HTTPS.'
    if [[ -z "$choice" ]]; then
        cat >> "$SCRIPT_DIR/$NGINX_CONF" <<EOF || fail "Could not write $NGINX_CONF"
        listen $LISTEN_ADDRESS:$LISTEN_PORT;
EOF
    else
        prompt 'Press Enter to create a self-signed certificate, otherwise provide manually later on.'
        if [[ -z "$choice" ]]; then
            require openssl
            openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
                -keyout "$SCRIPT_DIR/$SERVER_KEY" -out "$SCRIPT_DIR/$SERVER_CRT" \
                -subj "/CN=localhost" -addext "subjectAltName=DNS:localhost" || fail 'Certificate generation failed.'
            ok "Created self-signed key and certificate: $SERVER_KEY $SERVER_CRT"
        else
            info "Provide $SERVER_KEY and $SERVER_CRT before starting HTTPS."
        fi
        cat >> "$SCRIPT_DIR/$NGINX_CONF" <<EOF || fail "Could not write $NGINX_CONF"
        listen $LISTEN_ADDRESS:$LISTEN_PORT ssl;
        ssl_certificate server.crt;
        ssl_certificate_key server.key;
        ssl_protocols TLSv1.2 TLSv1.3;
        ssl_ciphers 'ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305';
        ssl_prefer_server_ciphers on;
EOF
    fi

    prompt 'Press Enter to continue without authentication, otherwise enter a username.'
    if [[ -n "$choice" ]]; then
        require htpasswd
        htpasswd -c -- "$SCRIPT_DIR/$PASSWD_FILE" "$choice" || fail 'Password file creation failed.'
        cat >> "$SCRIPT_DIR/$NGINX_CONF" <<'EOF' || fail "Could not write $NGINX_CONF"
        auth_basic "Notes";
        auth_basic_user_file passwd.ht;
EOF
        ok "Created password file $PASSWD_FILE with user $choice"
    fi

    local access="read-write" methods="GET PUT DELETE MKCOL" settings_methods="GET PUT"
    local session='location = /session.json {
            dav_methods PUT DELETE;
            add_header Cache-Control "no-store" always;
            limit_except GET PUT DELETE { deny all; }
        }'
    prompt 'Press Enter for read-write access, otherwise read-only.'
    if [[ -n "$choice" ]]; then
        methods="GET"
        settings_methods="GET"
        session=''
        access="read-only"
    fi

    local brand icon sort_order theme
    prompt "Press Enter to keep the default brand ($DEFAULT_BRAND), or enter a brand name."
    brand=${choice:-$DEFAULT_BRAND}
    prompt "Press Enter to keep the default icon ($DEFAULT_ICON), or enter an icon."
    icon=${choice:-$DEFAULT_ICON}
    prompt "Press Enter to keep the default theme ($DEFAULT_THEME), or enter a theme name.
        Light themes ~ light paper mint sky lavender sand
        Dark themes ~ midnight graphite forest amoled plum ember"
    theme=${choice:-$DEFAULT_THEME}
    prompt "Press Enter to keep the default sorting ($DEFAULT_SORT), or enter a sorting order.
        Modification date ~ modified-desc modified-asc 
        Creation date ~ created-desc created-asc 
        Note title ~ title-asc title-desc 
        Label order ~ label-asc label-desc"
    sort_order=${choice:-$DEFAULT_SORT}

    cat >> "$SCRIPT_DIR/$NGINX_CONF" <<EOF || fail "Could not write $NGINX_CONF"
        root .;
        index $HTML_FILE;
        client_max_body_size 0;

        ## Hide serve root credentials, certificates, configuration, logs, PID files or temporary uploads.
        location = / {
            add_header X-Notes-Access $access always;
            add_header Cache-Control "no-store" always;
            try_files /$HTML_FILE =404;
        }

        location = /$HTML_FILE {
            add_header X-Notes-Access $access always;
            add_header Cache-Control "no-store" always;
            try_files \$uri =404;
        }

        location = /$SETTINGS {
            dav_methods PUT;
            add_header Cache-Control "no-store" always;
            limit_except $settings_methods { deny all; }
        }

        $session

        location ^~ /$DATA_DIR/ {
            dav_methods PUT DELETE MKCOL;
            create_full_put_path off;
            dav_access user:rw;
            min_delete_depth 2;

            autoindex on;
            autoindex_format json;
            index .notes-no-index;
            default_type text/plain;

            add_header X-Content-Type-Options nosniff always;
            add_header Cache-Control "no-store" always;

            add_header Content-Security-Policy \$document_policy always;

            limit_except $methods {
                deny all;
            }
        }

        location / {
            return 404;
        }
    }
}
EOF
    printf '{\n  "brand": %s,\n  "icon": %s,\n  "theme": %s,\n  "sort": %s\n}\n' \
        "$(json_string "$brand")" "$(json_string "$icon")" "$(json_string "$theme")" \
        "$(json_string "$sort_order")" > "$SCRIPT_DIR/$SETTINGS" ||
        fail "Could not write $SETTINGS"

    ok "Nginx config created at $SCRIPT_DIR/$NGINX_CONF"
    ok "App settings saved to $SCRIPT_DIR/$SETTINGS"
    ok "Setup completed ($LISTEN_ADDRESS:$LISTEN_PORT)."
    info "Start the application using: $INVOKE start"
}

first_user() {
    local line=''
    [[ -f "$SCRIPT_DIR/$PASSWD_FILE" && -r "$SCRIPT_DIR/$PASSWD_FILE" ]] || return 1
    IFS= read -r line < "$SCRIPT_DIR/$PASSWD_FILE" || [[ -n "$line" ]] || return 1
    [[ "$line" == *:* && -n "${line%%:*}" ]] || return 1
    printf '%s\n' "${line%%:*}"
}

auth() {
    heading 'Authentication'
    if [[ ! -f "$SCRIPT_DIR/$PASSWD_FILE" ]]; then
        info 'Authentication is disabled.'
        return 0
    fi
    local username
    username=$(first_user) || fail "Could not read a username from $PASSWD_FILE"
    require htpasswd
    htpasswd -- "$SCRIPT_DIR/$PASSWD_FILE" "$username" || fail 'Password change failed.'
    ok "Password updated for $username"
}

show_mode() {
    local conf="$SCRIPT_DIR/$NGINX_CONF"
    if [[ ! -f "$conf" ]]; then
        info "Nginx config not found. Setup the app using: $INVOKE setup"
        return
    fi
    case "$(sed -n '/location .*\/data\//,$s/^[[:space:]]*limit_except[[:space:]]\+\([^{]*\) {.*/\1/p' "$conf")" in
        'GET') info 'Configured mode: read-only' ;;
        'GET PUT DELETE MKCOL') info 'Configured mode: read-write' ;;
        *) info 'Configured mode: unknown' ;;
    esac
}

show_help() {
    heading 'Commands'
    cat <<'EOF'
    setup          Interactive setup (required first time)
    status         Show configured access mode
    start          Start app
    test           Test Nginx config
    reload         Reload Nginx config
    quit           Stop app gracefully
    stop           Stop app forcefully
EOF
    local username
    if [[ ! -f "$SCRIPT_DIR/$PASSWD_FILE" ]]; then
        printf '    auth           Set password (disabled)\n'
    elif username=$(first_user); then
        printf '    auth           Set password for %s\n' "$username"
    else
        printf '    auth           Unable to read password file\n'
    fi
    cat <<'EOF'
    update         Update from git repo
    check          Check data and review deletions (requires jq)
    export [file]  Export notes and optional config (default: backup.tar.gz)
    import [file]  Import notes and config (default: backup.tar.gz)
EOF
    local alias_command
    printf -v alias_command '%q' "$SCRIPT_DIR/$SCRIPT_NAME"
    printf "\nOptional alias in ~/.bashrc:\n    alias notes='%s'\n\n" "${alias_command//\'/\'\\\'\'}"
    show_mode
    if [[ -f "$SCRIPT_DIR/$NGINX_CONF" ]]; then
        ok "Nginx config found. Start the app using: $INVOKE start"
    fi
}

# Export and import operate directly on the requested archive.
check_issue() {
    ((issues+=1))
    warn "$*"
}

check_delete() {
    local reply
    check_issue "$1"
    printf 'Enter to %s, anything else to keep: ' "${2:-delete}"
    IFS= read -r reply || fail 'Input closed. Check stopped.'
    if [[ -n "$reply" ]]; then
        ((kept+=1))
        return 1
    fi
    ((deleted+=1))
}

check_remove() {
    local action=delete
    [[ -d "$1" && ! -L "$1" ]] && action='delete directory and all contents'
    check_delete "$2: $1" "$action" || return 0
    if [[ $2 == Empty* ]]; then
        rmdir -- "$1" || fail "Cannot remove $1"
    else
        rm -rf -- "$1" || fail "Cannot delete $1"
    fi
}

update_json() {
    local file=$1 filter=$2 tmp
    shift 2
    tmp=$(mktemp "$file.XXXXXX") || fail 'Cannot create temporary file.'
    if ! cp -p -- "$file" "$tmp" ||
       ! jq "$@" "$filter" "$file" > "$tmp" ||
       ! mv -f -- "$tmp" "$file"; then
        rm -f -- "$tmp"
        fail "Cannot update $file"
    fi
}

check_json() {
    local file=$1 result row path
    local -a rows
    [[ ! -L "$file" ]] || return 1
    [[ -f "$file" ]] || { check_issue "Missing $file"; return 1; }
    [[ -r "$file" ]] || fail "Cannot read $file"
    # Paths include the array index for labels. Only inspect field names.
    result=$(jq -rs --arg file "${file##*/}" --arg required "$2" --arg optional "${3:-}" '
        ($required | split(" ")) as $need |
        ($optional | split(" ")) as $opt |
        if length != 1 then error("Expected one JSON document") else .[0] end |
        (if $file == "labels.json" then
            if type == "array" then to_entries[] | {path:[.key], obj:.value}
            else {path:[], obj:null} end
         else {path:[], obj:.} end) |
        .path as $p | .obj |
        if type != "object" then "shape "+($p|tojson)
        else (keys as $keys | ($need - $keys)[] | "missing "+(($p+[.])|tojson)),
             ((keys - $need - $opt)[] | "extra "+(($p+[.])|tojson))
        end' "$file" 2>/dev/null) || {
        case $? in
            4|5) check_remove "$file" 'Invalid JSON' ;;
            *) fail "Cannot check $file with jq" ;;
        esac
        return 1
    }
    [[ -n "$result" ]] || return 0
    mapfile -t rows <<< "$result"
    for row in "${rows[@]}"; do
        path=${row#* }
        case "${row%% *}" in
            missing) check_issue "$file missing field $path" ;;
            shape) check_issue "$file unexpected JSON structure at $path" ;;
            extra)
                check_delete "$file extra field $path" || continue
                update_json "$file" 'delpaths([$path])' --argjson path "$path" ;;
        esac
    done
}

check_label() {
    local file=$1 missing
    [[ $labels_ok == yes ]] || return
    missing=$(jq -c --slurpfile labels "$DATA_DIR/labels.json" '
        objects | .label | strings | select(length > 0) as $id |
        select(any($labels[0][]; .id == $id) | not) | $id' "$file") || fail "Cannot check $file"
    [[ -n "$missing" ]] || return
    check_delete "$file references missing label $missing" 'clear label' || return
    update_json "$file" '.label = ""'
}

check_attachments() {
    local meta="$1/attachments.json" dir="$1/attachments" overhead=$2 key item size
    local -A known=()
    [[ -d "$dir" && ! -L "$dir" ]] || { check_issue "Missing directory $dir"; return; }
    [[ -f "$meta" && ! -L "$meta" ]] || { check_issue "Missing $meta"; return; }
    if ! jq -es 'length == 1 and (.[0] | type == "array" and all(.[];
        (.key | type == "string" and test("^[a-f0-9]{12}(\\.[a-z0-9]{1,16})?$")) and
        (.name | type == "string" and length > 0 and . != "." and . != ".."
            and (test("[/\\\\[:cntrl:]]") | not)) and
        (.size | type == "number" and . >= 0 and . == floor and . <= 9007199254740991) and
        (.mtime | type == "string" and length > 0) and
        (.color | type == "string" and (. == "" or test("^#[0-9a-fA-F]{6}$"))) and
        (.caption | type == "string"))) ' "$meta" >/dev/null 2>&1; then
        check_issue "Invalid attachment metadata in $meta"
        return
    fi
    while IFS=$'\t' read -r key size; do
        ((attachments+=1))
        [[ -z "${known[$key]+x}" ]] || check_issue "Duplicate storage key in $meta: $key"
        known["$key"]=1
        if [[ ! -f "$dir/$key" || -L "$dir/$key" ]]; then
            check_issue "Missing file $dir/$key"
        elif [[ -n "$overhead" && $(wc -c < "$dir/$key") -ne $((size + overhead)) ]]; then
            check_issue "File size differs from metadata: $dir/$key"
        fi
    done < <(jq -r '.[] | [.key, .size] | @tsv' "$meta")
    for item in "$dir"/*; do
        [[ ! -L "$item" ]] || continue
        key=${item##*/}
        [[ -n "${known[$key]+x}" ]] || check_remove "$item" 'Unexpected attachment entry'
    done
}

check_storage() (
    require jq
    cd -- "$SCRIPT_DIR" || fail 'Cannot enter application directory.'
    [[ -d "$DATA_DIR" && ! -L "$DATA_DIR" ]] || fail "Cannot check $DATA_DIR"
    shopt -s nullglob dotglob
    local notes=0 attachments=0 issues=0 deleted=0 kept=0 entry item overhead
    local -a contents
    check_json "$SETTINGS" 'brand icon theme sort'
    local labels_ok=no
    if [[ -e "$DATA_DIR/labels.json" ]]; then
        if check_json "$DATA_DIR/labels.json" 'id name color' &&
           jq -e 'type == "array" and all(.[]; type == "object" and has("id"))' "$DATA_DIR/labels.json" >/dev/null; then
            labels_ok=yes
        fi
    fi
    for entry in "$DATA_DIR"/*; do
        [[ ! -L "$entry" ]] || continue
        case "${entry##*/}" in labels.json) continue ;; esac
        if [[ -f "$entry" ]]; then
            check_remove "$entry" 'Unexpected file'
        elif [[ -d "$entry" && ${entry##*/} =~ ^[a-f0-9]{32}$ ]]; then
            ((notes+=1))
            contents=("$entry"/*)
            if (( ! ${#contents[@]} )); then
                check_remove "$entry" 'Empty note directory'
                continue
            fi
            overhead=
            if check_json "$entry/note.json" 'title label created' 'encryption'; then
                check_label "$entry/note.json"
                # Version 1 adds a 12-byte nonce and a 16-byte authentication tag per file.
                if ! overhead=$(jq -er '
                    if type != "object" then empty
                    elif has("encryption") | not then 0
                    elif .encryption | type == "object" and .version == 1
                        and (.salt | type == "string" and length == 32 and test("^[a-f0-9]{32}$")) then 28
                    else empty
                    end' "$entry/note.json" 2>/dev/null); then
                    overhead=
                    check_issue "Invalid or unsupported encryption settings: $entry/note.json"
                fi
            fi
            [[ -f "$entry/note.md" && ! -L "$entry/note.md" ]] || check_issue "Missing $entry/note.md"
            check_attachments "$entry" "$overhead"
            for item in "${contents[@]}"; do
                case "${item##*/}" in note.json|note.md|attachments.json|attachments) continue ;; esac
                [[ ! -L "$item" ]] && check_remove "$item" 'Unexpected entry'
            done
        else
            check_remove "$entry" "Unexpected directory"
        fi
    done
    info "Notes: $notes | Attachments: $attachments | Issues: $issues | Deleted: $deleted | Kept: $kept"
)

export_notes() {
    heading 'Export'
    require tar
    local archive="${1:-$TAR_NAME}"
    cd -- "$SCRIPT_DIR" || fail 'Could not enter application directory.'
    [[ -d "$DATA_DIR" ]] || fail 'Notes directory missing. Nothing to export.'
    local -a files=("$DATA_DIR")
    local file
    prompt 'Press Enter to skip extra files (settings, config, password and certificates), otherwise include them.'
    if [[ -n "$choice" ]]; then
        for file in "$SETTINGS" "$NGINX_CONF" "$PASSWD_FILE" "$SERVER_CRT" "$SERVER_KEY"; do
            if [[ -f "$file" ]]; then files+=("$file"); fi
        done
    fi
    tar -czvf "$archive" -- "${files[@]}" || fail 'Archive creation failed.'
    ok "Archive created: $archive"
}

import_notes() {
    heading 'Import'
    require tar
    local archive="${1:-$TAR_NAME}"
    cd -- "$SCRIPT_DIR" || fail 'Could not enter application directory.'
    [[ -f "$archive" ]] || fail "Archive missing: $archive"
    tar -xzvf "$archive" || fail 'Archive extraction failed.'
    ok "Archive extracted into $SCRIPT_DIR"
}

# Only the explicit test command invokes nginx -t.
case "${1:-}" in
    '')     show_help ;;
    status) show_mode ;;
    setup)  setup ;;
    start|test|reload|quit|stop)
        heading "$1"
        require nginx
        checkconf
        case "$1" in
            start)  checkhtml; checkinstall; args=() ;;
            test)   args=(-t) ;;
            reload) args=(-s reload) ;;
            quit)   args=(-s quit) ;;
            stop)   args=(-s stop) ;;
        esac
        nginx -p "$SCRIPT_DIR/" -c "$NGINX_CONF" "${args[@]}" || fail "Nginx $1 failed."
        ok "Nginx $1 command completed."
        ;;
    auth)   auth ;;
    update)
        heading 'Update'
        require git
        git -C "$SCRIPT_DIR" pull || fail 'Git update failed.'
        ok 'Update completed.'
        ;;
    check)  check_storage ;;
    export) export_notes "${2:-}" ;;
    import) import_notes "${2:-}" ;;
    *)      fail "Invalid argument: $1" ;;
esac

# -------------------
# Author: Nelson.S
# -------------------
