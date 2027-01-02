#!/bin/bash
# Deploy the Canada Overpowered mod to the HOI4 mod directory.
# Copies files directly (symlinks break launcher thumbnail detection).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MOD_ROOT="$SCRIPT_DIR/.."
HOI4_DIR="$HOME/Documents/Paradox Interactive/Hearts of Iron IV"
HOI4_MOD_DIR="$HOI4_DIR/mod"
MOD_NAME="canada-overpowered"
DEST="$HOI4_MOD_DIR/$MOD_NAME"
LAUNCHER_DB="$HOI4_DIR/launcher-v2.sqlite"

if [ ! -d "$HOI4_MOD_DIR" ]; then
    echo "ERROR: HOI4 mod directory not found at: $HOI4_MOD_DIR"
    echo "Make sure Hearts of Iron IV has been launched at least once."
    exit 1
fi

# Write the outer .mod file with absolute path, reading version fields from descriptor.mod
MOD_VERSION=$(grep '^version=' "$MOD_ROOT/mod/descriptor.mod" | head -1 | sed 's/version=//' | tr -d '"')
SUPPORTED_VERSION=$(grep '^supported_version=' "$MOD_ROOT/mod/descriptor.mod" | head -1 | sed 's/supported_version=//' | tr -d '"')
REMOTE_FILE_ID=$(grep '^remote_file_id=' "$MOD_ROOT/mod/descriptor.mod" | head -1 | sed 's/remote_file_id=//' | tr -d '"')
cat > "$HOI4_MOD_DIR/$MOD_NAME.mod" <<EOF
version="$MOD_VERSION"
tags={
	"Alternative History"
	"Balance"
	"Gameplay"
}
name="Canada Overpowered"
picture="thumbnail.png"
supported_version="$SUPPORTED_VERSION"
path="$DEST"
remote_file_id="$REMOTE_FILE_ID"
EOF
echo "Wrote $MOD_NAME.mod"

# Remove existing symlink or directory
if [ -L "$DEST" ] || [ -d "$DEST" ]; then
    rm -rf "$DEST"
    echo "Removed existing $MOD_NAME"
fi

# Copy mod files (not symlink — launcher can't read thumbnails via symlinks)
cp -R "$MOD_ROOT/mod" "$DEST"
echo "Copied mod files to $DEST"

# Update launcher database thumbnail path if sqlite3 is available
if command -v sqlite3 &>/dev/null && [ -f "$LAUNCHER_DB" ]; then
    sqlite3 "$LAUNCHER_DB" "UPDATE mods SET thumbnailPath = '$DEST/thumbnail.png' WHERE displayName = 'Canada Overpowered';" 2>/dev/null
    echo "Updated launcher database thumbnail path"
fi

echo ""
echo "Done. Launch HOI4 and enable 'Canada Overpowered' in the mod launcher."
