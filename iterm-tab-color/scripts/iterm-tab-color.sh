#!/usr/bin/env bash
# iTerm2 tab color + title for Claude Code sessions
# Work: blue; personal: green. Dark = idle, bright = working. Clear on exit.
# Rex (TERM_PROGRAM=rex) has no tab colors, so there a colored circle leads the
# title instead: 🔵 work, 🟢 personal, then the session's name. Rex shows working
# and idle itself, from the status Claude Code reports over OSC 7501.
# Other terminals get nothing.

# Detect iTerm — directly or via tmux
IN_TMUX=0
IN_REX=0
if [[ "${TERM_PROGRAM:-}" == "rex" ]]; then
  IN_REX=1
elif [[ "${TERM_PROGRAM:-}" == "iTerm.app" ]]; then
  [[ -n "${TMUX:-}" ]] && IN_TMUX=1
elif [[ -n "${TMUX:-}" ]]; then
  # Inside tmux without TERM_PROGRAM — check outer terminal
  if tmux show-environment TERM_PROGRAM 2>/dev/null | grep -q 'iTerm.app'; then
    IN_TMUX=1
  else
    exit 0
  fi
else
  exit 0
fi

INPUT=$(cat)

# Extract fields from JSON without python — values are simple strings, no escaping needed
EVENT=$(echo "$INPUT" | grep -o '"hook_event_name":"[^"]*"' | cut -d'"' -f4)
CWD=$(echo "$INPUT" | grep -o '"cwd":"[^"]*"' | cut -d'"' -f4)
TOOL=$(echo "$INPUT" | grep -o '"tool_name":"[^"]*"' | cut -d'"' -f4)
PROMPT=$(echo "$INPUT" | grep -o '"prompt":"[^"]*"' | cut -d'"' -f4)
SESSION_ID=$(echo "$INPUT" | grep -o '"session_id":"[^"]*"' | cut -d'"' -f4)
TRANSCRIPT=$(echo "$INPUT" | grep -o '"transcript_path":"[^"]*"' | cut -d'"' -f4)
PROJECT="${CWD##*/}"
PROJECT="${PROJECT:-claude}"
# Home directory shows as ~ rather than the literal folder name
[[ "$CWD" == "$HOME" ]] && PROJECT="~"

# Output target — overridable for testing.
# Claude Code spawns hooks without a controlling terminal, so /dev/tty fails
# silently. Walk up the process tree to find an ancestor with a real TTY.
find_tty() {
  local pid=$PPID
  while [[ -n "$pid" && "$pid" != "0" && "$pid" != "1" ]]; do
    local t
    t=$(ps -o tty= -p "$pid" 2>/dev/null | tr -d ' ')
    if [[ -n "$t" && "$t" != "?"* ]]; then
      printf "/dev/%s" "$t"
      return 0
    fi
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
  done
  printf "/dev/tty"
}
TTY="${ITERM_TAB_COLOR_TTY:-$(find_tty)}"

# State file so "approval" persists across PostToolUse events from sub-agents.
# session_id is stable across all hook invocations in one session.
APPROVAL_FLAG="${ITERM_TAB_COLOR_APPROVAL_FLAG:-/tmp/iterm-tab-color-approval-${SESSION_ID}}"

# Debug logging — set ITERM_TAB_COLOR_DEBUG=1 to enable
# Logs are split per session: /tmp/iterm-tab-color-debug/{project}-{session}.log
DEBUG_DIR="${ITERM_TAB_COLOR_DEBUG_DIR:-/tmp/iterm-tab-color-debug}"
debug() {
  [[ "${ITERM_TAB_COLOR_DEBUG:-}" == "1" ]] || return 0
  mkdir -p "$DEBUG_DIR"
  local logfile="$DEBUG_DIR/${PROJECT}-${SESSION_ID:0:8}.log"
  local approval_exists="no"
  [[ -f "$APPROVAL_FLAG" ]] && approval_exists="yes"
  # Log the user's prompt as a context separator
  if [[ "$EVENT" == "UserPromptSubmit" && -n "$PROMPT" ]]; then
    local short="${PROMPT:0:120}"
    printf "%s ── %s ──\n" \
      "$(date '+%H:%M:%S.%3N' 2>/dev/null || date '+%H:%M:%S')" "$short" \
      >> "$logfile" 2>/dev/null || true
  fi
  printf "%s %-20s tool=%-20s flag=%s → %s (%s)\n" \
    "$(date '+%H:%M:%S.%3N' 2>/dev/null || date '+%H:%M:%S')" \
    "$EVENT" "${TOOL:-—}" "$approval_exists" "$STATUS" "$1" \
    >> "$logfile" 2>/dev/null || true
}

# Send an OSC escape sequence, wrapping in DCS passthrough for tmux
# Requires: set -g allow-passthrough on  (in tmux.conf)
osc() {
  if [[ "$IN_TMUX" -eq 1 ]]; then
    printf "\033Ptmux;\033\033]%s\a\033\\\\" "$1" >> "$TTY" 2>/dev/null || true
  else
    printf "\033]%s\a" "$1" >> "$TTY" 2>/dev/null || true
  fi
}

if [[ "$IN_REX" -eq 1 ]]; then
  STATUS="rex"; debug "title"
  if [ "$EVENT" = "SessionEnd" ]; then
    osc "0;"
    exit 0
  fi
  # The session's name, as Claude Code titles the tab: <transcript dir>/<id>/custom-title.json.
  NAME=""
  TITLE_FILE="${TRANSCRIPT%.jsonl}/custom-title.json"
  if [[ -n "$TRANSCRIPT" && -f "$TITLE_FILE" ]]; then
    NAME=$(grep -o '"customTitle":"[^"]*"' "$TITLE_FILE" | cut -d'"' -f4)
  fi
  if [[ "${CLAUDE_CONFIG_DIR:-}" == *personal* ]]; then MARK="🟢"; else MARK="🔵"; fi
  osc "0;$MARK ${NAME:-$PROJECT}"
  exit 0
fi

if [ "$EVENT" = "SessionEnd" ]; then
  rm -f "$APPROVAL_FLAG"
  STATUS="reset"; debug "clear"
  osc "6;1;bg;*;default"
  osc "0;"
  exit 0
fi

# Palette is chosen by which Claude config launched the session. The `pc`
# alias sets CLAUDE_CONFIG_DIR=~/.claude-personal, so personal sessions are
# green; every other config (work `c`, teams `tc`) is blue. Within each hue,
# dark means idle/waiting and bright means working.
if [[ "${CLAUDE_CONFIG_DIR:-}" == *personal* ]]; then
  WORK_R=50 WORK_G=184 WORK_B=102  # bright green = working
  WAIT_R=29 WAIT_G=73  WAIT_B=52   # dark green   = idle
else
  WORK_R=39 WORK_G=136 WORK_B=232  # bright blue = working
  WAIT_R=24 WAIT_G=59  WAIT_B=91   # dark blue   = idle
fi

case "$EVENT" in
  PermissionRequest)
    touch "$APPROVAL_FLAG"
    R=$WAIT_R G=$WAIT_G B=$WAIT_B; STATUS="approval" ;;
  UserPromptSubmit)
    rm -f "$APPROVAL_FLAG"
    R=$WORK_R G=$WORK_G B=$WORK_B; STATUS="working"  ;;
  PostToolUse)
    rm -f "$APPROVAL_FLAG"
    R=$WORK_R G=$WORK_G B=$WORK_B; STATUS="working"  ;;
  Notification)
    R=$WAIT_R G=$WAIT_G B=$WAIT_B; STATUS="done"     ;;
  Stop)
    rm -f "$APPROVAL_FLAG"
    R=$WAIT_R G=$WAIT_G B=$WAIT_B; STATUS="done"     ;;
  *)
    R=$WAIT_R G=$WAIT_G B=$WAIT_B; STATUS="waiting"  ;;
esac

debug "$( [[ "$R" -eq "$WORK_R" ]] && echo working || echo waiting )"

osc "6;1;bg;red;brightness;$R"
osc "6;1;bg;green;brightness;$G"
osc "6;1;bg;blue;brightness;$B"
osc "0;$PROJECT"
