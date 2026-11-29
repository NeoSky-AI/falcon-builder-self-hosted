#!/bin/sh
# Falcon Builder — one-command install (Community edition).
#
#   curl -fsSL https://falconbuilder.dev/install.sh | sh
#
# Options (or the environment variables in brackets):
#   --url URL          public URL users will open  [APP_URL]
#                      asked for when run in a terminal; default http://localhost:3000
#   --dir DIR          where to install            [FALCON_DIR]
#                      default /opt/falcon-builder as root, else ~/falcon-builder
#   --version VERSION  release to run, e.g. v0.11.0 or latest  [FALCON_VERSION]
#                      default: the release this repository ships
#   --bin-dir DIR      where to put the `falcon` command  [FALCON_BIN_DIR]
#   --install-docker   install Docker first if it is missing (Linux, via get.docker.com)
#   --no-start         configure only; start later with `falcon start`
#   -y, --yes          don't ask anything; use the options and defaults
#
# Pass options through the pipe with `sh -s --`, e.g.
#   curl -fsSL https://falconbuilder.dev/install.sh | sh -s -- --url https://falcon.example.com
#
# What it does: checks Docker, downloads this deployment repository, runs
# setup.sh (generates every secret into .env), optionally asks for SMTP and an
# OpenAI key, pulls the images, starts the stack, waits until it is healthy,
# and installs the `falcon` command (status, logs, upgrade, backup, restore…).
# Re-running it on an existing install changes nothing and prints its status.
#
# Everything is inside main(), so a download cut short runs nothing.
set -eu

REPO_URL="https://github.com/NeoSky-AI/falcon-builder-self-hosted"
TARBALL_URL="https://codeload.github.com/NeoSky-AI/falcon-builder-self-hosted/tar.gz/refs/heads/main"
MIN_COMPOSE="2.20"
MIN_MEM_MB=3500

# ── Output ──────────────────────────────────────────────────────────────────
if [ -t 1 ]; then
  B="$(printf '\033[1m')"; G="$(printf '\033[32m')"; Y="$(printf '\033[33m')"; R="$(printf '\033[31m')"; N="$(printf '\033[0m')"
else
  B=""; G=""; Y=""; R=""; N=""
fi
say()  { printf '%s\n' "$*"; }
step() { printf '\n%s==> %s%s\n' "$B" "$*" "$N"; }
ok()   { printf '%s✓%s %s\n' "$G" "$N" "$*"; }
warn() { printf '%s!%s %s\n' "$Y" "$N" "$*" >&2; }
die()  { printf '%s✗ %s%s\n' "$R" "$*" "$N" >&2; exit 1; }

# Prompts read the terminal, not stdin: under `curl | sh` stdin is this script.
TTY=""
can_ask() { [ -z "$ASSUME_YES" ] && [ -n "$TTY" ]; }
ask() { # PROMPT DEFAULT -> answer on stdout
  printf '%s' "$1" > "$TTY"
  IFS= read -r _a < "$TTY" || _a=""
  printf '%s' "${_a:-$2}"
}
ask_secret() { # PROMPT -> answer on stdout (not echoed)
  printf '%s' "$1" > "$TTY"
  stty -echo < "$TTY" 2>/dev/null || true
  IFS= read -r _a < "$TTY" || _a=""
  stty echo < "$TTY" 2>/dev/null || true
  printf '\n' > "$TTY"
  printf '%s' "$_a"
}
yes_no() { # PROMPT DEFAULT(y|n)
  _d="$2"
  _r="$(ask "$1" "$_d")"
  case "$_r" in [Yy]*) return 0 ;; *) return 1 ;; esac
}

# version_ge A B: is A >= B (dotted numbers, leading v ignored)
version_ge() {
  _a="${1#v}"; _b="${2#v}"
  for _i in 1 2 3; do
    _x="$(printf '%s' "$_a" | cut -d. -f"$_i" | sed 's/[^0-9].*//')"; _x="${_x:-0}"
    _y="$(printf '%s' "$_b" | cut -d. -f"$_i" | sed 's/[^0-9].*//')"; _y="${_y:-0}"
    [ "$_x" -gt "$_y" ] && return 0
    [ "$_x" -lt "$_y" ] && return 1
  done
  return 0
}

# Write NAME=VALUE into .env, replacing an existing line. Free-text values
# (passwords, From addresses) are single-quoted, which Compose reads literally
# (no $ interpolation); plain tokens like a version or port are written bare,
# the way setup.sh and upgrade.sh write and read them.
set_env() { # NAME VALUE
  case "$2" in *"'"*) die "$1 can't contain a single quote (')" ;; esac
  case "$2" in
    *[!A-Za-z0-9._:/@-]*|"") _q="'" ;;
    *) _q="" ;;
  esac
  _tmp=".env.install.$$"
  K="$1" V="$2" Q="$_q" awk '
    BEGIN { k = ENVIRON["K"]; v = ENVIRON["Q"] ENVIRON["V"] ENVIRON["Q"]; done = 0 }
    index($0, k "=") == 1 { print k "=" v; done = 1; next }
    { print }
    END { if (!done) print k "=" v }
  ' .env > "$_tmp"
  chmod 600 "$_tmp"
  mv "$_tmp" .env
}
get_env() { grep -E "^$1=" .env 2>/dev/null | head -n 1 | cut -d= -f2- | sed -e "s/^[\"']//" -e "s/[\"']\$//"; }

fetch() { # URL -> stdout
  if command -v curl >/dev/null 2>&1; then curl -fsSL "$1"
  elif command -v wget >/dev/null 2>&1; then wget -qO- "$1"
  else die "Need curl or wget to download Falcon Builder."
  fi
}

usage() {
  cat <<'USAGE'
Falcon Builder — one-command install (Community edition)

  curl -fsSL https://falconbuilder.dev/install.sh | sh
  curl -fsSL https://falconbuilder.dev/install.sh | sh -s -- --url https://falcon.example.com

  --url URL          public URL users will open (asked for in a terminal; default http://localhost:3000)
  --dir DIR          where to install (default /opt/falcon-builder as root, else ~/falcon-builder)
  --version VERSION  release to run, e.g. v0.11.0 or latest (default: the newest release)
  --bin-dir DIR      where to put the `falcon` command
  --install-docker   install Docker first if it is missing (Linux)
  --no-start         configure only; start later with `falcon start`
  -y, --yes          don't ask anything
USAGE
}

main() {
  APP_URL_IN="${APP_URL:-}"
  DIR="${FALCON_DIR:-}"
  VERSION="${FALCON_VERSION:-}"
  BIN_DIR="${FALCON_BIN_DIR:-}"
  INSTALL_DOCKER="${FALCON_INSTALL_DOCKER:-}"
  NO_START=""
  ASSUME_YES="${FALCON_YES:-}"

  while [ $# -gt 0 ]; do
    case "$1" in
      --url) APP_URL_IN="${2:-}"; shift 2 ;;
      --url=*) APP_URL_IN="${1#*=}"; shift ;;
      --dir) DIR="${2:-}"; shift 2 ;;
      --dir=*) DIR="${1#*=}"; shift ;;
      --version) VERSION="${2:-}"; shift 2 ;;
      --version=*) VERSION="${1#*=}"; shift ;;
      --bin-dir) BIN_DIR="${2:-}"; shift 2 ;;
      --bin-dir=*) BIN_DIR="${1#*=}"; shift ;;
      --install-docker) INSTALL_DOCKER=1; shift ;;
      --no-start) NO_START=1; shift ;;
      -y|--yes) ASSUME_YES=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown option: $1 (see --help)" ;;
    esac
  done

  if [ -z "$ASSUME_YES" ] && (: < /dev/tty) 2>/dev/null; then TTY=/dev/tty; fi

  say "${B}Falcon Builder — self-hosted install${N}"

  # ── System ────────────────────────────────────────────────────────────────
  step "Checking this machine"
  OS="$(uname -s)"
  case "$OS" in
    Linux|Darwin) ok "$OS ($(uname -m))" ;;
    *) die "Unsupported system: $OS. Use Linux or macOS (on Windows, run this inside WSL 2)." ;;
  esac

  if ! command -v docker >/dev/null 2>&1; then
    if [ "$OS" = Linux ] && { [ -n "$INSTALL_DOCKER" ] || { can_ask && yes_no "Docker is not installed. Install it now with Docker's official script? [y/N] " n; }; }; then
      if [ "$(id -u)" -ne 0 ] && ! command -v sudo >/dev/null 2>&1; then
        die "Installing Docker needs root. Re-run as root, or install Docker first: https://docs.docker.com/engine/install/"
      fi
      say "Installing Docker (https://get.docker.com)…"
      if [ "$(id -u)" -eq 0 ]; then fetch https://get.docker.com | sh; else fetch https://get.docker.com | sudo sh; fi
      command -v systemctl >/dev/null 2>&1 && { [ "$(id -u)" -eq 0 ] && systemctl enable --now docker || sudo systemctl enable --now docker; } >/dev/null 2>&1 || true
    elif [ "$OS" = Darwin ]; then
      die "Docker is not installed. Install Docker Desktop (https://docs.docker.com/desktop/setup/install/mac-install/), start it, then run this again."
    else
      die "Docker is not installed. Install Docker Engine (https://docs.docker.com/engine/install/) or re-run with --install-docker."
    fi
  fi

  if ! docker info >/dev/null 2>&1; then
    if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1 && sudo -n docker info >/dev/null 2>&1; then
      die "Docker needs sudo for your user. Add yourself to the docker group (sudo usermod -aG docker \$USER, then log in again) or run this as root."
    fi
    die "Docker is installed but not running (or you can't reach it). Start Docker, check \`docker info\` works, then run this again."
  fi
  ok "Docker $(docker version --format '{{.Server.Version}}' 2>/dev/null || echo '')"

  compose_v="$(docker compose version --short 2>/dev/null || true)"
  [ -n "$compose_v" ] || die "Docker Compose v2 is missing. Install the compose plugin: https://docs.docker.com/compose/install/"
  version_ge "$compose_v" "$MIN_COMPOSE" || die "Docker Compose $compose_v is too old; $MIN_COMPOSE or newer is needed."
  ok "Docker Compose $compose_v"

  mem_b="$(docker info --format '{{.MemTotal}}' 2>/dev/null || echo 0)"
  mem_mb=$((mem_b / 1024 / 1024))
  if [ "$mem_mb" -gt 0 ] && [ "$mem_mb" -lt "$MIN_MEM_MB" ]; then
    warn "Docker has ${mem_mb} MB of memory; 4 GB is recommended. It may run slowly or fail to start."
  elif [ "$mem_mb" -gt 0 ]; then
    ok "Memory available to Docker: $((mem_mb / 1024)) GB"
  fi

  # ── Where ─────────────────────────────────────────────────────────────────
  if [ -z "$DIR" ]; then
    if [ "$(id -u)" -eq 0 ]; then DIR=/opt/falcon-builder; else DIR="${HOME:-.}/falcon-builder"; fi
  fi
  case "$DIR" in /*) ;; *) DIR="$(pwd)/$DIR" ;; esac

  if [ -f "$DIR/.env" ] && [ -f "$DIR/docker-compose.yml" ]; then
    step "Falcon Builder is already installed in $DIR"
    install_cli
    say "Nothing was changed. Useful commands:"
    say "  falcon status     what's running"
    say "  falcon upgrade    move to the newest release"
    exit 0
  fi
  if [ -e "$DIR" ] && [ -n "$(ls -A "$DIR" 2>/dev/null)" ]; then
    die "$DIR already exists and isn't a Falcon Builder install. Choose another place with --dir."
  fi

  # ── Public URL ────────────────────────────────────────────────────────────
  if [ -z "$APP_URL_IN" ] && can_ask; then
    say
    say "Which address will people use to open Falcon Builder?"
    say "  On this computer only: press Enter for http://localhost:3000"
    say "  On a server: https://falcon.example.com (a DNS name pointing at this server,"
    say "  with ports 80, 443 and 9000 open; a certificate is obtained automatically)"
    APP_URL_IN="$(ask "Public URL [http://localhost:3000]: " "http://localhost:3000")"
  fi
  APP_URL_IN="${APP_URL_IN:-http://localhost:3000}"
  APP_URL_IN="${APP_URL_IN%/}"
  case "$APP_URL_IN" in
    http://*|https://*) ;;
    *) die "The URL must start with http:// or https:// (got: $APP_URL_IN)" ;;
  esac
  host="${APP_URL_IN#*://}"; host="${host%%/*}"; host="${host%%:*}"
  public=yes
  case "$host" in localhost|127.0.0.1) public="" ;; esac

  if [ -n "$public" ] && command -v ss >/dev/null 2>&1; then
    for p in 80 443 9000; do
      if ss -ltnH 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$p\$"; then
        warn "Port $p is already in use on this machine; Falcon Builder's proxy needs it."
      fi
    done
  fi

  if [ -n "$VERSION" ]; then
    case "$VERSION" in *[!A-Za-z0-9.-]*) die "Not a release name: $VERSION" ;; esac
    case "$VERSION" in latest|v[0-9]*) ;; *) die "Not a release name: $VERSION (expected v1.2.3 or latest)" ;; esac
  fi

  # ── Download ──────────────────────────────────────────────────────────────
  step "Downloading Falcon Builder to $DIR"
  parent="$(dirname "$DIR")"
  mkdir -p "$parent" 2>/dev/null || die "Can't create $parent. Choose another place with --dir, or run as root."
  if [ -n "${FALCON_SOURCE:-}" ]; then
    # Testing hook: install from a local checkout instead of GitHub.
    mkdir -p "$DIR"
    (cd "$FALCON_SOURCE" && tar cf - --exclude=./.env --exclude=./.env.bak --exclude=./backups .) | (cd "$DIR" && tar xf -)
  elif command -v git >/dev/null 2>&1; then
    git clone --quiet --depth 1 "$REPO_URL" "$DIR" || die "Download failed (git clone $REPO_URL)."
  else
    mkdir -p "$DIR"
    fetch "$TARBALL_URL" | tar xzf - --strip-components=1 -C "$DIR" || die "Download failed ($TARBALL_URL)."
  fi
  ok "Downloaded"
  cd "$DIR"

  # ── Configure ─────────────────────────────────────────────────────────────
  step "Configuring"
  APP_URL="$APP_URL_IN" sh ./setup.sh >/dev/null
  ok "Generated secrets and wrote $DIR/.env (keep a copy: it holds the encryption key for stored credentials)"

  if [ -n "$VERSION" ]; then
    set_env FALCON_VERSION "$VERSION"
  fi
  ok "Release: $(get_env FALCON_VERSION)"

  if can_ask; then
    say
    say "Email lets you invite teammates and reset passwords. You can add it later in $DIR/.env."
    if yes_no "Set up email (SMTP) now? [y/N] " n; then
      smtp_host="$(ask "  SMTP host (e.g. smtp.sendgrid.net): " "")"
      if [ -n "$smtp_host" ]; then
        set_env SMTP_HOST "$smtp_host"
        set_env SMTP_PORT "$(ask "  Port [587]: " 587)"
        smtp_user="$(ask "  Username (Enter for none): " "")"
        if [ -n "$smtp_user" ]; then
          set_env SMTP_USER "$smtp_user"
          set_env SMTP_PASS "$(ask_secret "  Password: ")"
        fi
        set_env SMTP_FROM "$(ask "  From address [Falcon Builder <noreply@$host>]: " "Falcon Builder <noreply@$host>")"
        ok "Email configured"
      fi
    fi
    say
    say "Knowledge bases embed documents with OpenAI. You can add a key later, or skip it."
    openai="$(ask_secret "OpenAI API key (Enter to skip): ")"
    if [ -n "$openai" ]; then set_env OPENAI_API_KEY "$openai"; ok "OpenAI key saved"; fi
  fi

  install_cli

  if [ -n "$NO_START" ]; then
    step "Configured, not started"
    say "Start it with: falcon start"
    exit 0
  fi

  # ── Start ─────────────────────────────────────────────────────────────────
  step "Downloading the images (the first time takes a few minutes)"
  pulled=""
  for attempt in 1 2 3; do
    if docker compose pull --quiet; then pulled=1; break; fi
    [ "$attempt" -lt 3 ] && { warn "Download failed; trying again ($attempt/3)…"; sleep $((attempt * 5)); }
  done
  if [ -z "$pulled" ]; then
    # Carry on only if every image is already here (e.g. a flaky registry on a re-run).
    missing=""
    for img in $(docker compose config --images 2>/dev/null); do
      docker image inspect "$img" >/dev/null 2>&1 || missing="$missing $img"
    done
    [ -z "$missing" ] || die "Downloading the images failed:$missing. Check the network, then run: falcon start"
    warn "Couldn't check for newer images; using the ones already on this machine."
  fi
  ok "Images ready"

  step "Starting Falcon Builder (database setup runs first; this can take a few minutes)"
  log="$DIR/.install.log"
  if ! docker compose up -d --wait --wait-timeout 600 > "$log" 2>&1; then
    tail -n 15 "$log" >&2 || true
    warn "Not everything started. Recent logs:"
    docker compose logs --no-color --tail 40 migrate web worker caddy 2>/dev/null || true
    die "Start failed. Fix the problem shown above, then run: falcon start   (full output: $log)"
  fi
  rm -f "$log"
  ok "Running"

  if [ -z "$public" ] && command -v curl >/dev/null 2>&1; then
    if curl -fsS -o /dev/null "$APP_URL_IN/api/auth-community/ok"; then ok "$APP_URL_IN answers"; else warn "$APP_URL_IN didn't answer yet; give it a minute (falcon status)."; fi
  fi

  step "Done"
  say "Open ${B}$APP_URL_IN${N} — the first account you create owns this instance;"
  say "invite everyone else from Settings → Team."
  if [ -n "$public" ]; then say "Make sure $host points at this server; the certificate is issued on the first visit."; fi
  if [ -z "$(get_env SMTP_HOST)" ]; then say "Email isn't set up yet: run 'falcon config' and set SMTP_HOST and SMTP_FROM."; fi
  say
  say "Manage it with the ${B}falcon${N} command: status · logs · upgrade · backup · restore · stop · start"
}

# Put a `falcon` command on PATH that runs this install's CLI.
install_cli() {
  [ -f "$DIR/falcon" ] || return 0
  chmod +x "$DIR/falcon" 2>/dev/null || true
  target="$BIN_DIR"
  if [ -z "$target" ]; then
    if [ -w /usr/local/bin ]; then target=/usr/local/bin
    else target="${HOME:-$DIR}/.local/bin"
    fi
  fi
  mkdir -p "$target" 2>/dev/null || { warn "Couldn't create $target; run the CLI as $DIR/falcon"; return 0; }
  cat > "$target/falcon.tmp.$$" <<EOF
#!/bin/sh
# Falcon Builder CLI — installed by install.sh. Runs the copy in your install.
FALCON_HOME="$DIR" exec "$DIR/falcon" "\$@"
EOF
  chmod 755 "$target/falcon.tmp.$$"
  mv "$target/falcon.tmp.$$" "$target/falcon"
  ok "Installed the falcon command in $target"
  case ":${PATH:-}:" in
    *":$target:"*) ;;
    *) warn "$target isn't on your PATH. Add it, or run $target/falcon" ;;
  esac
}

main "$@"
