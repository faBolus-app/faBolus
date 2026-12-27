#!/usr/bin/env bash
# A build step of the app, only in a project generated with iCloud on (scripts/generate-project.sh): names the app's iCloud
# folder in the built Info.plist, so the Files app shows it as "faBolus" and the backups can be copied or deleted there.
set -euo pipefail
plist="$TARGET_BUILD_DIR/$INFOPLIST_PATH"
container="NSUbiquitousContainers:iCloud.$APP_BUNDLE_ID"
edit() { /usr/libexec/PlistBuddy -c "$1" "$plist"; }
# A build that left the Info.plist as it was still has the entry.
edit "Delete :NSUbiquitousContainers" 2>/dev/null || true
edit "Add :NSUbiquitousContainers dict"
edit "Add :$container dict"
edit "Add :$container:NSUbiquitousContainerIsDocumentScopePublic bool true"
edit "Add :$container:NSUbiquitousContainerName string faBolus"
edit "Add :$container:NSUbiquitousContainerSupportedFolderLevels string None"
