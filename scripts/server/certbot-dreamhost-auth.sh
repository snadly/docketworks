#!/bin/bash
set -euo pipefail

# Certbot manual auth hook for Dreamhost DNS.
# Called by certbot during DNS-01 challenge to add TXT record.

# shellcheck source=certbot-dreamhost-api.sh
source "$(dirname "$0")/certbot-dreamhost-api.sh"

if ! find_zone; then
    echo "ERROR: cannot add the TXT record without its zone."
    exit 1
fi

echo "Adding DNS TXT record: $RECORD_NAME in $ZONE = $CERTBOT_VALIDATION"

dreamhost POST "$ZONE" \
    "{\"records\":[{\"name\":\"$RECORD_NAME\",\"type\":\"TXT\",\"fields\":{\"content\":\"$CERTBOT_VALIDATION\"}}]}"

# A retry reuses a pending authorization, so the value can already be there:
# DreamHost refuses it with dns_record_already_exists, the state auth wants.
if [[ "$REPLY_STATUS" == 400 && "$REPLY_BODY" == *'"code":"dns_record_already_exists"'* ]]; then
    echo "TXT record already present."
elif [[ "$REPLY_STATUS" == 2?? ]]; then
    echo "TXT record added successfully."
else
    echo "ERROR: Failed to add TXT record (HTTP $REPLY_STATUS)."
    echo "Response: $REPLY_BODY"
    exit 1
fi

# DreamHost applies the write to each of its nameservers separately, taking
# minutes (up to 519 s measured on 2027-01-01), and Let's Encrypt may ask any of
# them: wait until every one serves the value.
echo "Waiting for ns1-ns3.dreamhost.com to serve the record..."
DEADLINE=$((SECONDS + 1800))
for NS in ns1.dreamhost.com ns2.dreamhost.com ns3.dreamhost.com; do
    until grep -qF "\"$CERTBOT_VALIDATION\"" <<< "$(dig +short TXT "_acme-challenge.$CERTBOT_DOMAIN" "@$NS")"; do
        if (( SECONDS >= DEADLINE )); then
            echo "ERROR: $NS did not serve the TXT record within 30 minutes."
            exit 1
        fi
        sleep 10
    done
    echo "  $NS serves it (${SECONDS}s)."
done
