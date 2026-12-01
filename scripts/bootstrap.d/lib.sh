#!/usr/bin/env bash
# Shared helpers for Unix bootstrap scripts.

bootstrap_parse_args() {
  layer="terminal"
  use_bash=0
  set_shell=0
  update=0

  if (($#)); then
    # `layer` is consumed by the sourcing platform bootstrap script.
    # shellcheck disable=SC2034
    case "$1" in
      terminal|dev|mise) layer="$1"; shift ;;
      -h|--help) usage; exit 0 ;;
    esac
  fi

  while (($#)); do
    case "$1" in
      --bash) use_bash=1 ;;
      --set-shell) set_shell=1 ;;
      --update) update=1 ;;
      -h|--help) usage; exit 0 ;;
      *) printf 'Unknown argument: %s\n' "$1" >&2; usage; exit 2 ;;
    esac
    shift
  done
}

run() {
  "$@"
}

run_downloaded_script() {
  local url="$1"
  shift

  local installer_file status
  installer_file="$(mktemp)" || return 1

  if run curl -fsSL --retry 3 -o "$installer_file" "$url"; then
    if run sh "$installer_file" "$@"; then
      status=0
    else
      status=$?
    fi
  else
    status=$?
  fi

  rm -f -- "$installer_file"
  return "$status"
}

say() {
  printf '%s\n' "$*"
}

have() {
  command -v "$1" >/dev/null 2>&1
}

have_usable_brew() {
  (( EUID != 0 )) && have brew
}

bootstrap_prepare_root_environment() {
  (( EUID == 0 )) || return 0

  HOME=~root
  export HOME

  # Shared installs must stay world-readable regardless of root's umask.
  umask 022

  # Drop env vars leaked from a normal user's session or pointing to unsafe
  # locations; keep root's own values.
  local var
  for var in DOTFILES_BOOTSTRAP_BIN_DIR XDG_BIN_HOME XDG_CACHE_HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_RUNTIME_DIR ZDOTDIR ZIM_CONFIG_FILE MISE_HOME MISE_CONFIG_DIR MISE_DATA_DIR MISE_CACHE_DIR MISE_STATE_DIR MISE_TMP_DIR MISE_DOWNLOADS_DIR MISE_SHIMS_DIR MISE_RUSTUP_HOME MISE_CARGO_HOME; do
    case "${!var:-}" in
      "") ;;
      [!/]*|/home|/home/*|/Users|/Users/*|/tmp|/tmp/*|/var/tmp|/var/tmp/*|/run/user/[!0]*)
        unset "$var"
        ;;
    esac
  done
}

run_as_root() {
  if (( EUID == 0 )); then
    run "$@"
    return
  fi

  if have sudo; then
    run sudo "$@"
    return
  fi

  say "Root privileges are required to run: $*"
  say "Run bootstrap as root or install sudo."
  return 1
}

path_prepend() {
  local dir="$1"
  [[ -n "$dir" ]] || return 0

  case ":$PATH:" in
    *":$dir:"*) ;;
    *) PATH="$dir${PATH:+:$PATH}" ;;
  esac

  export PATH
}

path_remove_patterns() {
  local entry new_path old_ifs pattern

  (($#)) || return 0

  new_path=""
  old_ifs="$IFS"
  IFS=:
  for entry in $PATH; do
    for pattern in "$@"; do
      # Caller-provided patterns are intentionally expanded as globs.
      # shellcheck disable=SC2254
      case "$entry" in
        $pattern) continue 2 ;;
      esac
    done

    new_path="${new_path:+$new_path:}$entry"
  done
  IFS="$old_ifs"

  PATH="$new_path"
  export PATH
}

bootstrap_remove_root_unsafe_paths() {
  # Drop empty/relative entries, then user-writable locations. Keep in sync
  # with the root branch of dot_config/dotfiles/zsh/05-path.zsh.
  path_remove_patterns \
    "" \
    "[!/]*" \
    "/home" \
    "/home/*" \
    "/Users" \
    "/Users/*" \
    "/tmp" \
    "/tmp/*" \
    "/var/tmp" \
    "/var/tmp/*" \
    "/opt/homebrew/bin" \
    "/opt/homebrew/sbin"

  [[ -x /usr/local/bin/brew ]] && path_remove_patterns "/usr/local/bin" "/usr/local/sbin"
  return 0
}

path_contains_dir() {
  local search_path="$1"
  local dir="$2"

  [[ -n "$dir" ]] || return 1

  case ":$search_path:" in
    *":$dir:"*) return 0 ;;
    *) return 1 ;;
  esac
}

bootstrap_bin_dir() {
  if [[ -n "${DOTFILES_BOOTSTRAP_BIN_DIR:-}" ]]; then
    printf '%s\n' "$DOTFILES_BOOTSTRAP_BIN_DIR"
  elif (( EUID == 0 )); then
    # Root installs shared tools for all users.
    printf '%s\n' /usr/local/bin
  elif [[ -n "${XDG_BIN_HOME:-}" ]]; then
    printf '%s\n' "$XDG_BIN_HOME"
  else
    printf '%s\n' "$HOME/.local/bin"
  fi
}

bootstrap_prepare_path() {
  bootstrap_prepare_root_environment
  bootstrap_original_path="${bootstrap_original_path:-${PATH:-}}"

  if (( EUID == 0 )); then
    bootstrap_remove_root_unsafe_paths
  else
    path_prepend "/home/linuxbrew/.linuxbrew/bin"
    path_prepend "/usr/local/bin"
    path_prepend "/opt/homebrew/bin"
  fi
  path_prepend "$HOME/bin"
  path_prepend "$HOME/.local/bin"
  path_prepend "${XDG_BIN_HOME:-}"
  path_prepend "$(bootstrap_bin_dir)"

  if [[ "${OSTYPE:-}" != darwin* ]]; then
    path_prepend "${XDG_DATA_HOME:-$HOME/.local/share}/fnm"
  fi

  # Auto-preserve bash mode on bash-only machines during `bootstrap --update`.
  if (( ! use_bash )) && ! have zsh &&
     [[ -f "$HOME/.bashrc" ]] &&
     grep -Fq '# >>> chezmoi dotfiles bash start >>>' "$HOME/.bashrc"; then
    use_bash=1
  fi
}

update_source_repo() {
  (( update )) || return 0

  local repo_dir="$1"
  have git || {
    say "git is required for --update."
    return 1
  }

  if ! git -C "$repo_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    say "Skipping source update: $repo_dir is not a git worktree."
    return 0
  fi

  run git -C "$repo_dir" pull --ff-only
}

install_zimfw() {
  local zim_home="${ZDOTDIR:-$HOME}/.zim"
  local zimfw_file="$zim_home/zimfw.zsh"
  local zimrc_file="${ZIM_CONFIG_FILE:-${ZDOTDIR:-$HOME}/.zimrc}"
  local init_file="$zim_home/init.zsh"

  if [[ ! -f "$zimfw_file" ]]; then
    run mkdir -p "$zim_home"
    run curl -fsSL --create-dirs -o "$zimfw_file" \
      https://github.com/zimfw/zimfw/releases/latest/download/zimfw.zsh
  fi

  if [[ ! -f "$zimrc_file" ]]; then
    say "No .zimrc found at $zimrc_file. zimfw finishes setup on first zsh launch after chezmoi apply."
    return 0
  fi

  if [[ -f "$zimfw_file" ]]; then
    if [[ ! -f "$init_file" || "$zimrc_file" -nt "$init_file" ]]; then
      run zsh -lc "ZIM_HOME='$zim_home' ZIM_CONFIG_FILE='$zimrc_file' source '$zimfw_file' init"
    fi

    if (( update )); then
      run zsh -lc "ZIM_HOME='$zim_home' ZIM_CONFIG_FILE='$zimrc_file' source '$zimfw_file' update"
    fi
  fi
}

enable_bash_rc_block() {
  local repo_dir="$1"
  local script_file="$repo_dir/.chezmoiscripts/run_after_apply_upsert-bashrc-block.sh"

  [[ -f "$script_file" ]] || return 1
  run env DOTFILES_ENABLE_BASH=1 bash "$script_file"
}

apply_after_update() {
  (( update )) || return 0
  have chezmoi || {
    say "chezmoi is required for --update."
    return 1
  }
  if (( use_bash )); then
    run env DOTFILES_ENABLE_BASH=1 chezmoi apply
  else
    run chezmoi apply
  fi
}

print_manual_chezmoi_steps() {
  local chezmoi_bin chezmoi_dir original_path

  original_path="${bootstrap_original_path:-${PATH:-}}"

  say ""
  say "Next steps:"
  if have chezmoi; then
    chezmoi_bin="$(command -v chezmoi)"
    chezmoi_dir="$(dirname "$chezmoi_bin")"

    if ! path_contains_dir "$original_path" "$chezmoi_dir"; then
      say "  export PATH=\"$chezmoi_dir:\$PATH\""
    fi
  else
    say "  # Ensure chezmoi is installed and on PATH first."
  fi
  say "  chezmoi diff  # optional: review changes before apply"
  say "  chezmoi apply"
  if (( use_bash )); then
    say "  bash scripts/bootstrap terminal --bash --set-shell  # optional: set bash as default shell"
  else
    say "  bash scripts/bootstrap terminal --set-shell  # optional: set zsh as default shell"
  fi
}

current_login_shell() {
  local user entry
  user="$(id -un)" || return 1

  # macOS stores ordinary user accounts in Directory Services, not /etc/passwd.
  if [[ "${OSTYPE:-}" == darwin* ]]; then
    have dscl || return 1
    entry="$(dscl . -read "/Users/$user" UserShell 2>/dev/null)" || return 1
    [[ "$entry" == "UserShell: /"* ]] || return 1
    printf '%s\n' "${entry#UserShell: }"
    return 0
  fi

  if have getent; then
    entry="$(getent passwd "$user")" || return 1
  else
    entry="$(awk -F: -v user="$user" '$1 == user' /etc/passwd)" || return 1
  fi

  [[ -n "$entry" ]] || return 1
  printf '%s\n' "${entry##*:}"
}

set_shell_if_requested() {
  (( set_shell )) || return 0

  hash -r 2>/dev/null || true

  local shell_name="zsh"
  (( use_bash )) && shell_name="bash"

  have "$shell_name" || {
    say "Skipping --set-shell: $shell_name is not installed."
    return 0
  }

  local target_shell
  target_shell="$(command -v "$shell_name")"

  local current_shell
  if current_shell="$(current_login_shell)" && [[ "$current_shell" == "$target_shell" ]]; then
    say "Login shell is already $target_shell."
    return 0
  fi

  if [[ -r /etc/shells ]] && ! grep -qxF "$target_shell" /etc/shells; then
    say "Skipping --set-shell: $target_shell is not in /etc/shells."
    if (( EUID == 0 )); then
      say "Add it first with: echo $target_shell >> /etc/shells"
    else
      say "Add it first with: echo $target_shell | sudo tee -a /etc/shells"
    fi
    return 0
  fi

  if have chsh; then
    if run chsh -s "$target_shell"; then
      say "Default shell set to $target_shell (effective on next login)."
      return 0
    fi

    say "chsh failed to set $target_shell as the default shell."
    return 1
  fi

  if have usermod; then
    if run_as_root usermod -s "$target_shell" "$(id -un)"; then
      say "Default shell set to $target_shell via usermod (effective on next login)."
      return 0
    fi

    say "Failed to set $target_shell as the default shell."
    say "Run it manually as root: usermod -s $target_shell $(id -un)"
    return 1
  fi

  say "Skipping --set-shell: neither chsh nor usermod is available."
  say "Install the shell utilities, then re-run with --set-shell:"
  say "  Debian/Ubuntu: sudo apt-get install -y passwd"
  say "  Fedora/RHEL:   sudo dnf install -y util-linux-user"
  say "  Alpine:        sudo apk add shadow"
  return 0
}
