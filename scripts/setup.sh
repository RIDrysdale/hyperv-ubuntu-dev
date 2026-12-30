#!/usr/bin/env bash
# Per-user developer tooling for the dev VM.
#
# cloud-init runs this once, as your user, on first boot.
# It is safe to re-run at any time to repair or update tools:
#     bash /opt/devvm/setup.sh
#
# Toggle pieces off by setting them to 0, e.g.:
#     INSTALL_CLAUDE_CODE=0 bash /opt/devvm/setup.sh
#     INSTALL_CODEX=0 bash /opt/devvm/setup.sh

set -uo pipefail

INSTALL_UV="${INSTALL_UV:-1}"
INSTALL_CLAUDE_CODE="${INSTALL_CLAUDE_CODE:-1}"
INSTALL_CODEX="${INSTALL_CODEX:-1}"

export PATH="$HOME/.local/bin:$PATH"

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf '\nWARNING: %s\n' "$*" >&2; }

install_uv() {
  if command -v uv >/dev/null 2>&1; then
    log "uv is already installed; updating it"
    uv self update || true
  else
    log "Installing uv (Python versions, virtual environments, packages)"
    curl -LsSf https://astral.sh/uv/install.sh | sh
  fi
  log "Installing ruff (Python linter and formatter)"
  uv tool install ruff || uv tool upgrade ruff
}

install_claude_code() {
  if command -v claude >/dev/null 2>&1; then
    log "Claude Code is already installed (it updates itself)"
    return 0
  fi
  log "Installing Claude Code"
  curl -fsSL https://claude.ai/install.sh | bash
}

install_codex() {
  if command -v codex >/dev/null 2>&1; then
    log "OpenAI Codex CLI is already installed"
    return 0
  fi
  log "Installing OpenAI Codex CLI"
  curl -fsSL https://chatgpt.com/codex/install.sh | sh
}

configure_git() {
  log "Setting git defaults"
  if [[ -z "$(git config --global --get init.defaultBranch || true)" ]]; then
    git config --global init.defaultBranch main
  fi
}

mkdir -p "$HOME/projects" "$HOME/.local/bin"

configure_git || warn "git defaults were not set"

if [[ "$INSTALL_UV" == "1" ]]; then
  install_uv || warn "uv or ruff did not install. Re-run this script later."
fi

if [[ "$INSTALL_CLAUDE_CODE" == "1" ]]; then
  install_claude_code || warn "Claude Code did not install. Re-run this script later."
fi

if [[ "$INSTALL_CODEX" == "1" ]]; then
  install_codex || warn "Codex did not install. Re-run this script later."
fi

log "Done. Your workspace is ~/projects"
