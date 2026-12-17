#!/usr/bin/env bash
set -euo pipefail

NFS_SETUP_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NFS_ENV_FILE="$NFS_SETUP_ROOT/.env"

nfs_setup_error() {
  echo "ERROR: $*" >&2
  return 1
}

nfs_setup_prompt() {
  local label="$1" default="$2" answer=""
  if [ ! -t 0 ]; then
    nfs_setup_error "Interactive setup is required for $label. Set it in .env or pass it to make nfs-dev."
    return 1
  fi
  read -r -p "$label [$default]: " answer
  printf '%s' "${answer:-$default}"
}

nfs_setup_valid_env_path() {
  case "$1" in
    *[!a-zA-Z0-9_./-]*) return 1 ;;
  esac
  [ -d "$1" ]
}

nfs_setup_absolute_env_path() {
  local absolute
  absolute="$(cd -- "$1" && pwd -P)" || return 1
  printf '%s' "$absolute"
}

nfs_setup_write_env_value() {
  local key="$1" value="$2" temp
  temp="$(mktemp "$NFS_SETUP_ROOT/.env.XXXXXX")"
  awk -v key="$key" -v value="$value" '
    BEGIN { prefix = key "=" }
    index($0, prefix) == 1 {
      if (!written) print prefix value
      written = 1
      next
    }
    { print }
    END { if (!written) print prefix value }
  ' "$NFS_ENV_FILE" > "$temp"
  chmod 600 "$temp"
  mv "$temp" "$NFS_ENV_FILE"
}

nfs_setup_apply_make_override() {
  local key="$1" override="NFS_MAKE_OVERRIDE_$1" override_set="NFS_MAKE_OVERRIDE_SET_$1"
  if [ "${!override_set-0}" != 1 ]; then
    return 0
  fi
  export "$key=${!override-}"
}

nfs_setup_load_env_file() {
  local line key value
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    if [[ "$line" =~ ^[[:space:]]*(#.*)?$ ]]; then
      continue
    fi
    case "$line" in
      *=*)
        key="${line%%=*}"
        value="${line#*=}"
        ;;
      *) nfs_setup_error "Invalid .env line (expected KEY=VALUE): $line"; return 1 ;;
    esac
    if [[ ! "$key" =~ ^[A-Z_][A-Z0-9_]*$ ]] || \
      [[ "$key" == NFS_ENV_FILE ]] || [[ "$key" == NFS_SETUP_* ]]; then
      nfs_setup_error "Invalid or reserved .env key: $key"
      return 1
    fi
    # Treat .env values as data: do not expand variables or execute shell syntax.
    export "$key=$value"
  done < "$NFS_ENV_FILE"
}

nfs_setup_detect_repo() {
  local current="$1" fallback="$2" key="$3" label="$4" answer="" clone_url=""
  if nfs_setup_valid_env_path "$current"; then
    nfs_setup_absolute_env_path "$current" || return 1
    return 0
  fi
  answer="$(nfs_setup_prompt "$label checkout path" "$fallback")" || return 1
  case "$answer" in
    \~/*) answer="$HOME/${answer:2}" ;;
  esac
  if [ ! -e "$answer" ]; then
    case "$key" in
      PLUGIN_REPO) clone_url="https://github.com/ansible/ansible-backstage-plugins.git" ;;
      APME_REPO) clone_url="https://github.com/ansible/apme.git" ;;
    esac
    if [ -z "$clone_url" ]; then
      nfs_setup_error "No clone URL is configured for $label."
    fi
    if [ ! -t 0 ]; then
      nfs_setup_error "No $label checkout exists at $answer. Clone it there, then rerun make nfs-dev."
    fi
    read -r -p "Clone $label from $clone_url into $answer? [y/N] " NFS_SETUP_CLONE_REPO
    case "$NFS_SETUP_CLONE_REPO" in
      y|Y|yes|YES)
        mkdir -p "$(dirname "$answer")"
        git clone "$clone_url" "$answer" || return 1
        ;;
      *) nfs_setup_error "Clone $label into $answer, then rerun make nfs-dev." ;;
    esac
  fi
  if ! nfs_setup_valid_env_path "$answer"; then
    nfs_setup_error "$label checkout does not exist or its path contains unsupported characters: $answer"
    return 1
  fi
  answer="$(nfs_setup_absolute_env_path "$answer")" || {
    nfs_setup_error "Could not resolve $label checkout path: $answer"
    return 1
  }
  nfs_setup_write_env_value "$key" "$answer"
  printf '%s' "$answer"
}

if [ ! -f "$NFS_ENV_FILE" ]; then
  echo "First-run Portal setup: creating .env from .env.example."
  cp "$NFS_SETUP_ROOT/.env.example" "$NFS_ENV_FILE"
  chmod 600 "$NFS_ENV_FILE"
fi

# Make has already parsed .env before reaching this script. Read it as data
# after setup so first-run values are available without treating .env as Bash.
nfs_setup_load_env_file

# Preserve command-line values after reading .env. This matters on a first
# run because Make parsed before the wizard created the file.
for NFS_SETUP_OVERRIDE_KEY in AAP_MOCK PORTAL_ONLY PORTAL_PROFILE \
  PORTAL_EXTRA_PLUGINS APME_BASE_URL APME_NETWORK PLUGIN_REPO APME_REPO \
  NFS_PACKAGE_MODE NFS_PREPARE_ONLY SKIP_EXPORT EXPORT_PLUGINS PLUGIN_REF \
  APME_DYNAMIC_DIR NFS_PORTAL_ARTIFACT_DIR NFS_MOCK_AAP_IDENTITY NFS_MOCK_AAP_SIGN_IN \
  NFS_RHDH_IMAGE FRESH; do
  nfs_setup_apply_make_override "$NFS_SETUP_OVERRIDE_KEY"
done

# Use Make's normalized value from .env and command-line input, including its
# handling of the removed compose-only APME hostname.
if [ "${NFS_EFFECTIVE_APME_BASE_URL_SET:-0}" = 1 ]; then
  APME_BASE_URL="$NFS_EFFECTIVE_APME_BASE_URL"
  export APME_BASE_URL
fi

NFS_SETUP_PREPARE_ONLY="${NFS_PREPARE_ONLY:-0}"

NFS_SETUP_PLUGIN_DEFAULT="${PLUGIN_REPO:-$HOME/github/ansible-backstage-plugins}"
PLUGIN_REPO="$(nfs_setup_detect_repo "${PLUGIN_REPO:-}" "$NFS_SETUP_PLUGIN_DEFAULT" PLUGIN_REPO "Plugin source")"
export PLUGIN_REPO
if [ -n "${NFS_PORTAL_ARTIFACT_DIR:-}" ]; then
  NFS_PORTAL_ARTIFACT_DIR="$(nfs_setup_absolute_env_path "$NFS_PORTAL_ARTIFACT_DIR")" || \
    nfs_setup_error "NFS_PORTAL_ARTIFACT_DIR must point to extracted Portal plugins."
  export NFS_PORTAL_ARTIFACT_DIR
  export SKIP_EXPORT=1
fi
if [ -n "${APME_DYNAMIC_DIR:-}" ]; then
  APME_DYNAMIC_DIR="$(nfs_setup_absolute_env_path "$APME_DYNAMIC_DIR")" || \
    nfs_setup_error "APME_DYNAMIC_DIR must point to an existing APME export directory."
  export APME_DYNAMIC_DIR
fi

if [ "$(uname -s)" = Darwin ]; then
  NFS_SETUP_NEEDS_BREW=0
  if ! command -v node >/dev/null 2>&1 || \
    [ "$(node -p 'Number(process.versions.node.split(".")[0])' 2>/dev/null || echo 0)" -lt 22 ]; then
    NFS_SETUP_NEEDS_BREW=1
  fi
  if [ "$NFS_SETUP_PREPARE_ONLY" != 1 ] && \
    { ! command -v podman >/dev/null 2>&1 || ! podman compose version >/dev/null 2>&1; }; then
    NFS_SETUP_NEEDS_BREW=1
  fi
  if [ "$NFS_SETUP_NEEDS_BREW" = 1 ]; then
    command -v brew >/dev/null 2>&1 || \
      nfs_setup_error "Homebrew is required for guided macOS dependency installation. Install it, then rerun make nfs-dev."
    NFS_SETUP_NODE_BIN="$(brew --prefix node@22 2>/dev/null || true)/bin"
    if [ -x "$NFS_SETUP_NODE_BIN/node" ]; then
      PATH="$NFS_SETUP_NODE_BIN:$PATH"
      export PATH
    fi
    echo "The RHDH 2.1 setup needs Podman, Node 22, and Podman Compose."
    if [ -t 0 ]; then
      read -r -p "Install them with Homebrew now? [y/N] " NFS_SETUP_INSTALL_TOOLS
    else
      NFS_SETUP_INSTALL_TOOLS=n
    fi
    case "$NFS_SETUP_INSTALL_TOOLS" in
      y|Y|yes|YES)
        brew install node@22 podman podman-compose
        NFS_SETUP_NODE_BIN="$(brew --prefix node@22)/bin"
        PATH="$NFS_SETUP_NODE_BIN:$PATH"
        export PATH
        ;;
      *) nfs_setup_error "Install the dependencies with 'brew install node@22 podman podman-compose', then rerun make nfs-dev." ;;
    esac
  fi
fi

for NFS_SETUP_COMMAND in git node corepack; do
  command -v "$NFS_SETUP_COMMAND" >/dev/null 2>&1 || \
    nfs_setup_error "Required command '$NFS_SETUP_COMMAND' is missing. Install it and rerun make nfs-dev."
done

NFS_SETUP_NODE_MAJOR="$(node -p 'Number(process.versions.node.split(".")[0])')"
[ "$NFS_SETUP_NODE_MAJOR" -ge 22 ] || \
  nfs_setup_error "Node 22 or newer is required; found $(node --version)."

if [ "${SKIP_EXPORT:-0}" != 1 ]; then
  NFS_SETUP_YARN_VERSION="$(cd "$PLUGIN_REPO" && corepack yarn --version)" || \
    nfs_setup_error "Corepack could not select Yarn in $PLUGIN_REPO. Check its packageManager setting and rerun make nfs-dev."
  case "$NFS_SETUP_YARN_VERSION" in
    4.*) ;;
    *) nfs_setup_error "Yarn 4 is required by the plugin checkout; found $NFS_SETUP_YARN_VERSION." ;;
  esac
fi

NFS_SETUP_SELECTED_PLUGINS="$(node "$NFS_SETUP_ROOT/scripts/nfs-composition.mjs")"
NFS_SETUP_NEEDS_APME=0
if printf '%s\n' "$NFS_SETUP_SELECTED_PLUGINS" | grep -q '^apme/'; then
  NFS_SETUP_NEEDS_APME=1
fi
NFS_SETUP_APME_URL="${APME_BASE_URL:-http://host.containers.internal:8080}"
NFS_SETUP_APME_URL="${NFS_SETUP_APME_URL%/}"
NFS_SETUP_LOCAL_APME=0
case "$NFS_SETUP_APME_URL" in
  ""|http://host.containers.internal:8080|http://localhost:8080|http://127.0.0.1:8080|http://gateway:8080)
    NFS_SETUP_LOCAL_APME=1
    ;;
esac
if [ "$NFS_SETUP_NEEDS_APME" = 1 ] && [ "$NFS_SETUP_LOCAL_APME" = 1 ] && \
  [ "$NFS_SETUP_PREPARE_ONLY" != 1 ]; then
  NFS_SETUP_APME_DEFAULT="${APME_REPO:-$HOME/github/apme}"
  APME_REPO="$(nfs_setup_detect_repo "${APME_REPO:-}" "$NFS_SETUP_APME_DEFAULT" APME_REPO "APME")"
  export APME_REPO
fi
if [ "$NFS_SETUP_PREPARE_ONLY" != 1 ]; then
  for NFS_SETUP_COMMAND in curl podman; do
    command -v "$NFS_SETUP_COMMAND" >/dev/null 2>&1 || \
      nfs_setup_error "Required command '$NFS_SETUP_COMMAND' is missing. Install it and rerun make nfs-dev."
  done
  podman compose version >/dev/null 2>&1 || \
    nfs_setup_error "Podman Compose is unavailable. Install podman-compose and rerun make nfs-dev."
fi

if [ "$NFS_SETUP_PREPARE_ONLY" != 1 ] && [ "$(uname -s)" = Darwin ] && ! podman info >/dev/null 2>&1; then
  NFS_SETUP_MACHINES="$(podman machine list --format '{{.Name}}' 2>/dev/null || true)"
  if [ -n "$NFS_SETUP_MACHINES" ]; then
    podman machine start
  else
    if [ ! -t 0 ]; then
      nfs_setup_error "No Podman machine exists. Run 'podman machine init && podman machine start', then rerun make nfs-dev."
    fi
    read -r -p "Initialize and start the local Podman machine? [Y/n] " NFS_SETUP_START_MACHINE
    case "$NFS_SETUP_START_MACHINE" in
      n|N|no|NO) nfs_setup_error "Start a Podman machine, then rerun make nfs-dev." ;;
      *) podman machine init; podman machine start ;;
    esac
  fi
fi

if [ "$NFS_SETUP_NEEDS_APME" = 1 ] && [ "$NFS_SETUP_LOCAL_APME" = 1 ] && \
  [ "$NFS_SETUP_PREPARE_ONLY" != 1 ] && ! command -v tox >/dev/null 2>&1; then
  if ! command -v uv >/dev/null 2>&1; then
    if [ "$(uname -s)" = Darwin ] && command -v brew >/dev/null 2>&1 && [ -t 0 ]; then
      read -r -p "Install uv with Homebrew so the local APME tools can be installed? [Y/n] " NFS_SETUP_INSTALL_UV
      case "$NFS_SETUP_INSTALL_UV" in
        n|N|no|NO) nfs_setup_error "Install uv and tox, or configure a reachable remote APME_BASE_URL, then rerun make nfs-dev." ;;
        *) brew install uv ;;
      esac
    else
      nfs_setup_error "Local APME requires tox. Install uv first, then run 'uv tool install tox --with tox-uv', or configure a reachable remote APME_BASE_URL."
    fi
  fi
  if [ -t 0 ]; then
    read -r -p "Install tox with uv for the local APME stack? [Y/n] " NFS_SETUP_INSTALL_TOX
    case "$NFS_SETUP_INSTALL_TOX" in
      n|N|no|NO) nfs_setup_error "Install tox with 'uv tool install tox --with tox-uv', then rerun make nfs-dev." ;;
      *) uv tool install tox --with tox-uv; export PATH="$HOME/.local/bin:$PATH" ;;
    esac
  else
    nfs_setup_error "APME requires tox. Install it with 'uv tool install tox --with tox-uv', then rerun make nfs-dev."
  fi
fi

if [ "$NFS_SETUP_NEEDS_APME" = 1 ] && [ "$NFS_SETUP_LOCAL_APME" = 1 ] && \
  [ "$NFS_SETUP_PREPARE_ONLY" != 1 ] && ! command -v envsubst >/dev/null 2>&1; then
  if [ "$(uname -s)" = Darwin ] && command -v brew >/dev/null 2>&1; then
    NFS_SETUP_GETTEXT_PREFIX="$(brew --prefix gettext 2>/dev/null || true)"
    if [ ! -x "$NFS_SETUP_GETTEXT_PREFIX/bin/envsubst" ]; then
      if [ -t 0 ]; then
        read -r -p "Install GNU gettext (provides envsubst for APME) with Homebrew? [Y/n] " NFS_SETUP_INSTALL_GETTEXT
      else
        NFS_SETUP_INSTALL_GETTEXT=n
      fi
      case "$NFS_SETUP_INSTALL_GETTEXT" in
        n|N|no|NO) nfs_setup_error "Install GNU gettext with 'brew install gettext', then rerun make nfs-dev." ;;
        *) brew install gettext ;;
      esac
      NFS_SETUP_GETTEXT_PREFIX="$(brew --prefix gettext)"
    fi
    PATH="$NFS_SETUP_GETTEXT_PREFIX/bin:$PATH"
    export PATH
  else
    nfs_setup_error "APME requires envsubst from GNU gettext. Install gettext with your system package manager, then rerun make nfs-dev."
  fi
  command -v envsubst >/dev/null 2>&1 || \
    nfs_setup_error "GNU gettext installed, but envsubst is still unavailable. Check that the gettext bin directory is on PATH."
fi

if [ "${SKIP_EXPORT:-0}" != 1 ] && [ ! -d "$PLUGIN_REPO/node_modules" ] && [ ! -f "$PLUGIN_REPO/.pnp.cjs" ]; then
  if [ ! -f "$PLUGIN_REPO/package.json" ]; then
    nfs_setup_error "PLUGIN_REPO does not contain package.json: $PLUGIN_REPO"
  fi
  if [ -t 0 ]; then
    read -r -p "Install plugin workspace dependencies with Corepack/Yarn? [Y/n] " NFS_SETUP_INSTALL_YARN
    case "$NFS_SETUP_INSTALL_YARN" in
      n|N|no|NO) nfs_setup_error "Run 'corepack yarn install --immutable' in PLUGIN_REPO, then rerun make nfs-dev." ;;
      *) (cd "$PLUGIN_REPO" && corepack yarn install --immutable) ;;
    esac
  else
    nfs_setup_error "Plugin dependencies are missing. Run 'corepack yarn install --immutable' in $PLUGIN_REPO, then rerun make nfs-dev."
  fi
fi
