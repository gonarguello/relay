# shellcheck shell=bash
# Helpers de tests: entorno aislado (HOME, git, config y estado de relay en tmp)
# y un workspace "acme" con remotes bare: acme-docs, acme-api, acme-web.

RELAY_HOME=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
export RELAY_HOME
RELAY="$RELAY_HOME/bin/relay"

setup_env() {
  export TEST_ROOT=$BATS_TEST_TMPDIR
  export HOME=$TEST_ROOT/home
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL=$TEST_ROOT/gitconfig
  export GIT_CONFIG_NOSYSTEM=1
  git config --global user.name relay-test
  git config --global user.email relay-test@example.invalid
  git config --global init.defaultBranch main
  git config --global advice.detachedHead false
  export RELAY_CONFIG_DIR=$TEST_ROOT/config
  export RELAY_STATE_DIR=$TEST_ROOT/state
  export RELAY_NO_GH=1
  export NO_COLOR=1 RELAY_NO_UI=1
  unset RELAY_WORKSPACE_ROOT
  export WS=$TEST_ROOT/ws/acme
  export REMOTES=$TEST_ROOT/remotes
  mkdir -p "$WS" "$REMOTES"
}

# make_repo <nombre> — remote bare + clon en $WS con un commit inicial en main.
make_repo() {
  local name=$1
  git init -q --bare "$REMOTES/$name.git"
  git clone -q "$REMOTES/$name.git" "$WS/$name" 2>/dev/null
  printf '# %s\n' "$name" >"$WS/$name/README.md"
  git -C "$WS/$name" add README.md
  git -C "$WS/$name" commit -q -m "init $name"
  git -C "$WS/$name" push -q -u origin main 2>/dev/null
}

# make_workspace — acme-docs (con .relay/project.conf commiteado), acme-api, acme-web.
make_workspace() {
  make_repo acme-docs
  make_repo acme-api
  make_repo acme-web
  mkdir -p "$WS/acme-docs/.relay"
  cat >"$WS/acme-docs/.relay/project.conf" <<'EOF'
PROJECT=acme
REPOS="acme-api:api acme-web:web"
BASE_BRANCH=main
BRANCH_TYPES="feat fix"
TRACKER=jira
TRACKER_URL_TEMPLATE="https://acme.example/browse/{TICKET}?a=1&b=2"
EOF
  printf 'juan=juanperez-gh\nana=ana-dev  # comentario\n' >"$WS/acme-docs/.relay/team.conf"
  git -C "$WS/acme-docs" add .relay
  git -C "$WS/acme-docs" commit -q -m "relay config"
  git -C "$WS/acme-docs" push -q 2>/dev/null
}

# other_clone <repo> — segundo clon (simula otra máquina o un compañero).
other_clone() {
  local name=$1 dir=$TEST_ROOT/other/$1
  if [[ ! -d $dir ]]; then
    mkdir -p "$TEST_ROOT/other"
    git clone -q "$REMOTES/$name.git" "$dir" 2>/dev/null
  fi
  printf '%s' "$dir"
}

# push_commit_from_other <repo> [rama] — commit nuevo en origin desde otro clon.
push_commit_from_other() {
  local name=$1 branch=${2:-main} dir
  dir=$(other_clone "$name")
  git -C "$dir" fetch -q origin
  git -C "$dir" checkout -q -B "$branch" "origin/$branch" 2>/dev/null || git -C "$dir" checkout -q -b "$branch"
  printf 'x %s\n' "$RANDOM" >>"$dir/README.md"
  git -C "$dir" commit -q -am "remote change"
  git -C "$dir" push -q origin "$branch" 2>/dev/null
}

current_branch() { git -C "$1" symbolic-ref --short HEAD; }

# Fakes de hc / herdr-app / flock / claude (F2+).
setup_fakes() {
  export FAKE_HC_DIR=$TEST_ROOT/fakehc
  mkdir -p "$FAKE_HC_DIR"
  export RELAY_HC_BIN=$RELAY_HOME/tests/fakes/hc
  export RELAY_HERDR_APP_BIN=$RELAY_HOME/tests/fakes/herdr-app
  export RELAY_FLOCK_BIN=$RELAY_HOME/tests/fakes/flock
  export PATH="$RELAY_HOME/tests/fakes:$RELAY_HOME/bin:$PATH"
  export RELAY_SUPERVISE_IDLE_SLEEP=0.2
}

# Ticket listo para despachar: rama de docs con spec, pusheada. Sin ramas de código.
ready_ticket() {
  local t=$1
  (cd "$WS" && "$RELAY" init "$t") 2>/dev/null
  git -C "$WS/acme-docs" push -q -u origin "feat/$t" 2>/dev/null
}

repo_urls() { printf 'acme-api=%s,acme-web=%s' "$REMOTES/acme-api.git" "$REMOTES/acme-web.git"; }
remote_has_branch() { git --git-dir="$REMOTES/$1.git" rev-parse --verify -q "$2" >/dev/null; }
