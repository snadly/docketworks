#!/bin/bash
set -euo pipefail

# Certbot manual cleanup hook for Dreamhost DNS.
# Called by certbot after DNS-01 challenge to remove TXT record.

# shellcheck source=certbot-dreamhost-api.sh
source "$(dirname "$0")/certbot-dreamhost-api.sh"

if ! find_zone; then
    echo "WARNING: TXT record left in place (non-fatal)."
    exit 0
fi

echo "Removing DNS TXT record: $RECORD_NAME in $ZONE = $CERTBOT_VALIDATION"

dreamhost DELETE "$ZONE" \
    "{\"record\":{\"name\":\"$RECORD_NAME\",\"type\":\"TXT\",\"value\":\"$CERTBOT_VALIDATION\"}}"

# 404: the record is already gone, which is the state cleanup wants.
if [[ "$REPLY_STATUS" == 2?? || "$REPLY_STATUS" == 404 ]]; then
    echo "TXT record removed successfully."
else
    echo "WARNING: Failed to remove TXT record (non-fatal, HTTP $REPLY_STATUS)."
    echo "Response: $REPLY_BODY"
fi
