#!/bin/sh
set -eu

helper_binary="$BUILT_PRODUCTS_DIR/ShichiZipMetadataHelper"
digest_output="$DERIVED_FILE_DIR/PrivacyExportMetadataHelperHash.h"
helper_digest=$(/usr/bin/openssl dgst -sha256 -r "$helper_binary")
helper_digest=${helper_digest%% *}
case "$helper_digest" in
  *[!0-9a-f]*|'') echo 'Invalid metadata helper digest.' >&2; exit 1 ;;
esac
[ "${#helper_digest}" = 64 ] || exit 1
/bin/mkdir -p "$DERIVED_FILE_DIR"
/usr/bin/printf '#define SHICHIZIP_METADATA_HELPER_SHA256 "%s"\n' "$helper_digest" > "$digest_output.tmp"
if [ -f "$digest_output" ] && /usr/bin/cmp -s "$digest_output.tmp" "$digest_output"; then
  /bin/rm -f "$digest_output.tmp"
else
  /bin/mv -f "$digest_output.tmp" "$digest_output"
fi
