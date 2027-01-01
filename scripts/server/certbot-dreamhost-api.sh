#!/bin/bash
# Shared by the certbot DreamHost DNS hooks (sourced, not run). Resolves the
# API key, finds the DreamHost zone holding the challenge record, and sends
# requests to DreamHost's v1 DNS API.
#
# Requires: a v1 API key with DNS Full Access, in DREAMHOST_API_KEY or
# /etc/letsencrypt/dreamhost-api-key.txt. Keys from the legacy API, retired
# November 2026, are refused with HTTP 401.
# Certbot provides: CERTBOT_DOMAIN, CERTBOT_VALIDATION

if [[ -n "${DREAMHOST_API_KEY:-}" ]]; then
    API_KEY="$DREAMHOST_API_KEY"
elif [[ -f /etc/letsencrypt/dreamhost-api-key.txt ]]; then
    API_KEY="$(tr -d '[:space:]' < /etc/letsencrypt/dreamhost-api-key.txt)"
else
    echo "ERROR: No Dreamhost API key found."
    echo "Set DREAMHOST_API_KEY env var or create /etc/letsencrypt/dreamhost-api-key.txt"
    exit 1
fi

DREAMHOST_DNS_API="https://api.dreamhost.com/v1/dns"

# dreamhost METHOD PATH [JSON_BODY] sets REPLY_BODY and REPLY_STATUS. The key
# reaches curl on stdin, never in its arguments, which any local user can read
# from /proc while curl runs.
dreamhost() {
    local args=(-sS -X "$1" -H @- -H 'Accept: application/json' -w $'\n%{http_code}')
    if [[ $# -eq 3 ]]; then
        args+=(-H 'Content-Type: application/json' --data-binary "$3")
    fi
    local reply
    reply="$(printf 'Authorization: Bearer %s\n' "$API_KEY" | curl "${args[@]}" "$DREAMHOST_DNS_API/$2")"
    REPLY_STATUS="${reply##*$'\n'}"
    REPLY_BODY="${reply%$'\n'*}"
}

# find_zone sets ZONE, the nearest parent of CERTBOT_DOMAIN that DreamHost
# hosts (docketworks.site for the wildcard, morrissheetmetal.co.nz for
# office), and RECORD_NAME, the challenge name relative to it. It returns 1
# after printing DreamHost's answer when the lookup fails; each hook decides
# whether that is fatal.
find_zone() {
    ZONE="$CERTBOT_DOMAIN"
    while true; do
        dreamhost GET "$ZONE?name=@&type=NS"
        if [[ "$REPLY_STATUS" == 2?? ]]; then
            break
        fi
        if [[ "$REPLY_STATUS" != 404 || "$ZONE" != *.*.* ]]; then
            echo "DreamHost zone lookup for $CERTBOT_DOMAIN failed at $ZONE (HTTP $REPLY_STATUS)."
            echo "Response: $REPLY_BODY"
            return 1
        fi
        ZONE="${ZONE#*.}"
    done
    RECORD_NAME="_acme-challenge.${CERTBOT_DOMAIN}"
    RECORD_NAME="${RECORD_NAME%."$ZONE"}"
}
