#!/bin/bash

SCRIPT_NAME="${BASH_SOURCE##*/}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" || exit 1
DATA_DIR="data"
TEMP_DIR="temp"
MIME_LINK="mime.types"
NGINX_CONF="nginx.conf"
HTML_FILE="main.html"
PASSWD_FILE="passwd.ht"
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

setup() {
    heading 'Setup'
    warn "Setup replaces $NGINX_CONF. Existing credentials may be deleted or overwritten."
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

    cat >> "$SCRIPT_DIR/$NGINX_CONF" <<EOF || fail "Could not write $NGINX_CONF"
        root .;
        index main.html;
        client_max_body_size 0;

        ## Hide serve root credentials, certificates, configuration, logs, PID files or temporary uploads.
        location = / {
            try_files /main.html =404;
        }

        location = /main.html {
            try_files \$uri =404;
        }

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

            ## For added security - uncomment one of these
            #add_header Content-Security-Policy "sandbox; default-src 'none'" always;
            #add_header Content-Security-Policy "sandbox; default-src 'none'; media-src 'self'" always;


            limit_except GET PUT DELETE MKCOL {
                deny all;
            }
        }

        location / {
            return 404;
        }
    }
}
EOF
    ok "Nginx config created at $SCRIPT_DIR/$NGINX_CONF"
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

show_help() {
    heading 'Commands'
    cat <<'EOF'
    setup          Interactive setup (required first time)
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
    export [file]  Export notes and optional config (default: backup.tar.gz)
    import [file]  Import notes and config (default: backup.tar.gz)
EOF
    local alias_command
    printf -v alias_command '%q' "$SCRIPT_DIR/$SCRIPT_NAME"
    printf "\nOptional alias in ~/.bashrc:\n    alias notes='%s'\n\n" "${alias_command//\'/\'\\\'\'}"
    if [[ -f "$SCRIPT_DIR/$NGINX_CONF" ]]; then
        ok "Nginx config found. Start the app using: $INVOKE start"
    else
        info "Nginx config not found. Setup the app using: $INVOKE setup"
    fi
}

# Export and import operate directly on the requested archive.
export_notes() {
    heading 'Export'
    require tar
    local archive="${1:-$TAR_NAME}"
    cd -- "$SCRIPT_DIR" || fail 'Could not enter application directory.'
    [[ -d "$DATA_DIR" ]] || fail 'Notes directory missing. Nothing to export.'
    local -a files=("$DATA_DIR")
    local file
    prompt 'Press Enter to skip extra files (config, password and certificates), otherwise include them.'
    if [[ -n "$choice" ]]; then
        for file in "$NGINX_CONF" "$PASSWD_FILE" "$SERVER_CRT" "$SERVER_KEY"; do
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
        git -C "$SCRIPT_DIR" pull origin main || fail 'Git update failed.'
        ok 'Update completed.'
        ;;
    export) export_notes "${2:-}" ;;
    import) import_notes "${2:-}" ;;
    *)      fail "Invalid argument: $1" ;;
esac

# -------------------
# Author: Nelson.S
# -------------------
