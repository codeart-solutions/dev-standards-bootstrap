#!/usr/bin/env sh
# Bootstrap autocontido do @codeart-solutions/dev-standards.
# Uso (após publicação do repo público; URL pinada por tag — ver BOOTSTRAP_PUBLIC_BASE):
#   curl -fsSL https://raw.githubusercontent.com/codeart-solutions/dev-standards-bootstrap/v2.7.1/install.sh | sh
#   curl -fsSL .../install.sh | sh -s -- --with-ecc
#   curl -fsSL .../install.sh | sh -s -- --version 2.7.1
# CI / cloud agent (sem terminal): exporte NODE_AUTH_TOKEN (PAT com read:packages) antes de rodar.
# O token do ambiente é validado, não é pedido nem ecoado e não é gravado em disco nem no repo.
#
# Não passa o token no argv. Validação via curl --config - (header só no stdin).

set -eu

PACKAGE_NAME='@codeart-solutions/dev-standards'
# Troque KIT_VERSION junto com package.json / BOOTSTRAP_PUBLIC_BASE.
KIT_VERSION='2.7.1'
PACKAGE_META_URL='https://npm.pkg.github.com/@codeart-solutions%2fdev-standards'
PACKAGES_REGISTRY='https://npm.pkg.github.com'
SCOPE_REGISTRY_KEY='@codeart-solutions:registry'
AUTH_TOKEN_KEY='//npm.pkg.github.com/:_authToken'
PAT_CREATE_URL='https://github.com/settings/tokens/new?scopes=read:packages&description=codeart-dev-standards'

npmrc_path() {
  if [ -n "${npm_config_userconfig:-}" ]; then
    printf '%s\n' "$npm_config_userconfig"
    return 0
  fi
  printf '%s\n' "${HOME}/.npmrc"
}

status_message() {
  code=$1
  case $code in
    401)
      printf '%s\n' "401: token inválido ou sem a permissão read:packages."
      printf '%s\n' "Crie um PAT classic só com read:packages em ${PAT_CREATE_URL} e autorize o SSO da organização se ela pedir."
      ;;
    403)
      printf '%s\n' "403: SSO da organização não autorizado para este token, ou sem acesso ao pacote."
      printf '%s\n' "Autorize o SSO do token na organização codeart-solutions e confira Read no pacote. PAT: ${PAT_CREATE_URL}"
      ;;
    404)
      printf '%s\n' "404: sem acesso ao pacote ou escopo/registry errado."
      printf '%s\n' "Confira se o token tem Read em ${PACKAGE_NAME} no GitHub Packages. PAT: ${PAT_CREATE_URL}"
      ;;
    *)
      printf '%s\n' "Falha ao validar o token no GitHub Packages (HTTP ${code}). PAT: ${PAT_CREATE_URL}"
      ;;
  esac
}

# Remove artefatos de clipboard (CRLF, ZWSP, NBSP, controles). PAT não tem whitespace.
# Sem isso, Bearer difere do .npmrc manual e o registry responde 401 falso.
# POSIX: printf octal only (no \x — quebra sed no Git Bash/Windows).
normalize_package_token() {
  # tr: controles/ASCII ws; sed: UTF-8 clipboard junk via octal byte sequences.
  printf '%s' "$1" | tr -d '\000-\037\177\r\n\t\f\v ' | sed "$(
    printf 's|%s||g;s|%s||g;s|%s||g;s|%s||g;s|%s||g;s|%s||g;s|%s||g;s|%s||g;s|%s||g' \
      "$(printf '\342\200\213')" \
      "$(printf '\342\200\214')" \
      "$(printf '\342\201\240')" \
      "$(printf '\342\200\257')" \
      "$(printf '\342\200\250')" \
      "$(printf '\343\200\200')" \
      "$(printf '\302\255')" \
      "$(printf '\302\240')" \
      "$(printf '\357\273\277')"
  )"
}

# Formato após normalizar: só [A-Za-z0-9_], mín. 30 (classic/OAuth/installation/hex). Nunca ecoa o valor.
is_valid_package_token() {
  printf '%s' "$1" | grep -Eq '^[A-Za-z0-9_]{30,}$'
}

# Valida o token sem colocá-lo no argv: o header vai só no stdin do --config.
# Formato inválido → "invalid_format" (nunca 401); existing_token_ok trata como sem auth.
validate_token() {
  token=$(normalize_package_token "$1")
  if ! is_valid_package_token "$token"; then
    token=''
    printf '%s\n' "invalid_format"
    return 0
  fi
  # Escapa aspas/barra para o formato de --config do curl.
  escaped=$(printf '%s' "$token" | sed 's/\\/\\\\/g; s/"/\\"/g')
  code=$(
    printf 'header = "Authorization: Bearer %s"\nheader = "Accept: application/vnd.npm.install-v1+json; q=1.0, application/json; q=0.8, */*"\n' "$escaped" | curl -sS -o /dev/null -w '%{http_code}' \
      --config - \
      --max-redirs 0 \
      "$PACKAGE_META_URL" || true
  )
  escaped=''
  token=''
  printf '%s\n' "$code"
}

read_npmrc_value() {
  file=$1
  key=$2
  if [ ! -f "$file" ]; then
    return 0
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    # Remove CR final se houver
    line=$(printf '%s' "$line" | tr -d '\r')
    case $line in
      \#*|'') continue ;;
    esac
    case $line in
      "${key}="*)
        printf '%s\n' "${line#"${key}="}"
        return 0
        ;;
    esac
  done < "$file"
}

# Mescla escopo+token no .npmrc do usuário: preserva outras linhas, troca entradas antigas.
# umask 077 antes do tmp com o token; chmod 600 falha alto se não aplicar.
merge_npmrc() {
  current_file=$1
  token=$2
  out_file=$3
  tmp=${out_file}.tmp.$$
  old_umask=$(umask)
  umask 077

  : > "$tmp"
  if [ -f "$current_file" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      trimmed=$(printf '%s' "$line" | tr -d '\r')
      case $trimmed in
        '') continue ;;
        "${SCOPE_REGISTRY_KEY}="*) continue ;;
        "${AUTH_TOKEN_KEY}="*) continue ;;
      esac
      printf '%s\n' "$trimmed" >> "$tmp"
    done < "$current_file"
  fi
  token=$(normalize_package_token "$token")
  printf '%s=%s\n' "$SCOPE_REGISTRY_KEY" "$PACKAGES_REGISTRY" >> "$tmp"
  printf '%s=%s\n' "$AUTH_TOKEN_KEY" "$token" >> "$tmp"
  mv "$tmp" "$out_file"
  umask "$old_umask"
  chmod 600 "$out_file"
}

# Garante @codeart-solutions:registry=… mesmo quando a auth já existe (sem pedir token).
ensure_scope_registry() {
  file=$1
  existing=$(read_npmrc_value "$file" "$AUTH_TOKEN_KEY" || true)
  if [ -z "${existing:-}" ]; then
    return 1
  fi
  merge_npmrc "$file" "$existing" "$file"
  existing=''
}

# Pedido mascarado em /dev/tty (curl|sh não deixa o stdin livre).
# Bash/zsh: read -s. POSIX sh (dash): stty -echo + read.
# /dev/tty pode existir sem controlling terminal (ENXIO); só use se a escrita de teste funcionar.
prompt_token() {
  token=''
  tty=''
  if [ -r /dev/tty ] && [ -w /dev/tty ] && printf '' >/dev/tty 2>/dev/null; then
    tty=/dev/tty
  fi
  # Sem TTY útil: não ler stdin (no curl|sh o pipe já foi consumido / não é o token).
  if [ -z "$tty" ]; then
    printf '%s\n' "Sem terminal para pedir o token. Configure ~/.npmrc (ou NODE_AUTH_TOKEN) e rode de novo, ou execute em um TTY." >&2
    exit 2
  fi

  printf 'Token do GitHub Packages (não será exibido): ' > "$tty"

  if [ -n "${BASH_VERSION:-}${ZSH_VERSION:-}" ]; then
    # shellcheck disable=SC2162
    IFS= read -r -s token < "$tty" || true
  else
    saved=$(stty -g < "$tty")
    stty -echo < "$tty"
    # shellcheck disable=SC2162
    IFS= read -r token < "$tty" || true
    stty "$saved" < "$tty"
  fi

  printf '\n' > "$tty"
  token=$(normalize_package_token "$token")
  printf '%s' "$token"
}

require_node() {
  if ! command -v node >/dev/null 2>&1; then
    printf '%s\n' "Node.js 22+ é necessário. Instale em https://nodejs.org/ e rode de novo." >&2
    exit 2
  fi
  if ! command -v npx >/dev/null 2>&1; then
    printf '%s\n' "npx não encontrado. Reinstale o Node.js 22+ (inclui npm/npx) e rode de novo." >&2
    exit 2
  fi
  major=$(node -p "process.versions.node.split('.')[0]" 2>/dev/null || printf '0')
  if [ "$major" -lt 22 ]; then
    printf '%s\n' "Node.js 22+ é necessário (encontrado $(node -v)). Atualize e rode de novo." >&2
    exit 2
  fi
  if ! command -v curl >/dev/null 2>&1; then
    printf '%s\n' "curl é necessário para validar o token sem expô-lo no argv." >&2
    exit 2
  fi
}

existing_token_ok() {
  file=$1
  existing=$(read_npmrc_value "$file" "$AUTH_TOKEN_KEY" || true)
  registry=$(read_npmrc_value "$file" "$SCOPE_REGISTRY_KEY" || true)
  if [ -z "${existing:-}" ]; then
    return 1
  fi
  if [ -n "${registry:-}" ] && [ "$registry" != "$PACKAGES_REGISTRY" ]; then
    existing=''
    return 1
  fi
  code=$(validate_token "$existing")
  existing=''
  case $code in
    200|201|204) return 0 ;;
    *) return 1 ;;
  esac
}

run_kit_install() {
  printf '%s\n' "Instalando ${PACKAGE_NAME}@${KIT_VERSION}…" >&2
  # Após gravar o .npmrc, o npx usa a credencial do arquivo — sem token no argv/env.
  # Pin da versão: o CLI reutiliza auth do ~/.npmrc e não pede de novo (evita exit 2 no curl|sh).
  npx -y "${PACKAGE_NAME}@${KIT_VERSION}" install "$@"
}

# Igual ao run_kit_install, mas troca o subshell pelo npx (exec): o kill do trap alcança o npx.
run_kit_install_exec() {
  printf '%s\n' "Instalando ${PACKAGE_NAME}@${KIT_VERSION}…" >&2
  exec npx -y "${PACKAGE_NAME}@${KIT_VERSION}" install "$@"
}

# NODE_AUTH_TOKEN do ambiente: sem prompt, sem gravar o token. O npx lê um userconfig temporário
# (cópia do ~/.npmrc sem as chaves do escopo + referência ${NODE_AUTH_TOKEN}), removido ao sair.
# A cópia pode ter tokens de outros registries: some também em HUP/INT/TERM, e o script sai com 128+sinal
# (um trap por sinal; um trap só com "rm" engoliria o sinal e sairia 0). O npx roda em segundo plano com
# "wait" para o trap valer na hora, e não depois de o npx terminar.
cleanup_scratch() {
  if [ -n "${scratch:-}" ]; then
    rm -rf "$scratch"
  fi
}

stop_install_child() {
  if [ -n "${install_pid:-}" ]; then
    kill -TERM "$install_pid" 2>/dev/null || true
    wait "$install_pid" 2>/dev/null || true
    install_pid=''
  fi
}

on_install_signal() {
  signal_exit=$1
  stop_install_child
  cleanup_scratch
  trap - EXIT
  exit "$signal_exit"
}

install_with_env_token() {
  NODE_AUTH_TOKEN=$1
  export NODE_AUTH_TOKEN
  shift
  file=$(npmrc_path)
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/team-standards.XXXXXX")
  install_pid=''
  trap 'cleanup_scratch' EXIT
  trap 'on_install_signal 129' HUP
  trap 'on_install_signal 130' INT
  trap 'on_install_signal 143' TERM
  merge_npmrc "$file" '${NODE_AUTH_TOKEN}' "$scratch/npmrc"
  printf '%s\n' "Usando NODE_AUTH_TOKEN do ambiente (sem gravar o token em disco)." >&2
  status=0
  # Um "&" sem job control liga o stdin do job a /dev/null, e o npx perderia o terminal (o gcloud.mjs
  # só instala o gcloud se o stdin for um terminal). "<&0" no job não resolve (o dash já o recebe como
  # /dev/null), então o stdin original vai por um descritor salvo antes do "&".
  if ( exec 3<&0 ) 2>/dev/null; then exec 3<&0; else exec 3</dev/null; fi
  (
    npm_config_userconfig="$scratch/npmrc"
    export npm_config_userconfig
    run_kit_install_exec "$@" <&3 3<&-
  ) &
  install_pid=$!
  exec 3<&-
  wait "$install_pid" || status=$?
  install_pid=''
  cleanup_scratch
  trap - EXIT HUP INT TERM
  return "$status"
}

write_and_install() {
  token=$1
  shift
  file=$(npmrc_path)
  dir=$(dirname "$file")
  mkdir -p "$dir"
  merge_npmrc "$file" "$token" "$file"
  token=''
  printf '%s\n' "Registry @codeart-solutions configurado em ${file}." >&2
  run_kit_install "$@"
}

main() {
  require_node
  file=$(npmrc_path)
  env_token=$(normalize_package_token "${NODE_AUTH_TOKEN:-}")
  if [ -n "$env_token" ]; then
    code=$(validate_token "$env_token")
    case $code in
      200|201|204) ;;
      invalid_format)
        printf '%s\n' "NODE_AUTH_TOKEN em formato inválido (esperado [A-Za-z0-9_] com pelo menos 30 caracteres, sem aspas)." >&2
        env_token=''
        exit 2
        ;;
      *)
        status_message "$code" >&2
        env_token=''
        exit 2
        ;;
    esac
    install_with_env_token "$env_token" "$@"
    return $?
  fi
  if existing_token_ok "$file"; then
    printf '%s\n' "Auth válida já presente em ${file}; pulando o pedido de token." >&2
    ensure_scope_registry "$file"
    run_kit_install "$@"
    return 0
  fi
  token=$(prompt_token)
  if [ -z "$token" ]; then
    printf '%s\n' "Token vazio. Nada foi instalado." >&2
    exit 2
  fi
  code=$(validate_token "$token")
  case $code in
    200|201|204) ;;
    invalid_format)
      printf '%s\n' "Token em formato inválido (esperado [A-Za-z0-9_] com pelo menos 30 caracteres, sem aspas)." >&2
      token=''
      exit 2
      ;;
    *)
      status_message "$code" >&2
      token=''
      exit 2
      ;;
  esac
  write_and_install "$token" "$@"
}

# Modo de teste: só define helpers (source com BOOTSTRAP_INSTALL_LIB=1).
if [ "${BOOTSTRAP_INSTALL_LIB:-}" = "1" ]; then
  return 0 2>/dev/null || exit 0
fi

main "$@"
