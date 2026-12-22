#!/usr/bin/env bash
# Sourced by the scripts that build. The Command Line Tools alone can't build faBolus (no iOS SDK, no SwiftData
# macros), and are what `xcode-select` names on a Mac where Xcode was installed after them. With nothing chosen
# (`DEVELOPER_DIR`), such a Mac uses /Applications/Xcode.app. An Xcode chosen either way is left alone.
if [ -z "${DEVELOPER_DIR:-}" ]; then
  case "$(xcode-select -p 2>/dev/null || true)" in
    "" | */CommandLineTools*)
      if [ -d /Applications/Xcode.app/Contents/Developer ]; then
        export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
      fi
      ;;
  esac
fi
