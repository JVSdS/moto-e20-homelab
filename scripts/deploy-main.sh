#!/usr/bin/env bash
# Implanta services/dashboard-api/main.py no celular (somente esse arquivo).
# Roda no PC, executado pelo próprio usuário. Uso: scripts/deploy-main.sh [host-ssh]
set -euo pipefail

HOST="${1:-moto-e20}"
APP="/home/devops/apps/healthcheck"
FILE="services/dashboard-api/main.py"
PGREP="venv/bin/[u]vicorn main:app"

die() { echo "ERRO: $*" >&2; exit 1; }
remote() { ssh -o BatchMode=yes "$HOST" "$@"; }
sha() { sha256sum | cut -d' ' -f1; }

cd "$(git rev-parse --show-toplevel)"
tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT

# 1) Local: implanta sempre a versão commitada
git diff --quiet HEAD -- "$FILE" || die "$FILE tem mudanças não commitadas"
git show "HEAD:$FILE" > "$tmp"
new_hash=$(sha < "$tmp")

# 2) O main.py do celular precisa corresponder a algum commit conhecido
remote_hash=$(remote "tr -d '\r' < $APP/main.py | sha256sum | cut -d' ' -f1")
match=""
for c in $(git log --format=%h -- "$FILE"); do
  [ "$(git show "$c:$FILE" | sha)" = "$remote_hash" ] && { match="$c"; break; }
done
[ -n "$match" ] || die "o main.py do celular não bate com nenhum commit (há mudanças só lá)"
[ "$remote_hash" != "$new_hash" ] || { echo "O celular já está na versão do HEAD."; exit 0; }

# 3) Pré-condições remotas (nada de segredo é impresso)
remote "grep -q '^API_KEY=[^[:space:]\"#]' $APP/.env" || die "API_KEY ausente ou vazia no .env remoto"
remote "pgrep -x cron >/dev/null" || die "cron não está rodando: o watchdog não reiniciaria a API"
remote "crontab -l 2>/dev/null | grep -q watchdog.sh" || die "watchdog.sh não está no crontab do devops"
code=$(remote "curl -s -o /dev/null -w '%{http_code}' http://localhost:8000/ || true")
[ "$code" = "200" ] || die "a API não responde 200 antes da atualização (respondeu $code)"
old_pid=$(remote "pgrep -f '$PGREP' || true")
[ "$(echo "$old_pid" | wc -w)" -eq 1 ] || die "esperava 1 processo uvicorn, achei: ${old_pid:-nenhum}"

echo "Celular está no commit $match; vai para $(git rev-parse --short HEAD). PID atual: $old_pid"
read -r -p "Continuar? (digite sim) " ans
[ "$ans" = "sim" ] || die "cancelado"

# 4) Envio atômico com backup
stamp=$(date +%Y%m%d-%H%M%S)
remote "cat > $APP/main.py.new" < "$tmp"
[ "$(remote "sha256sum $APP/main.py.new | cut -d' ' -f1")" = "$new_hash" ] \
  || { remote "rm -f $APP/main.py.new"; die "hash do arquivo enviado não confere"; }
remote "cp -p $APP/main.py $APP/main.py.bak-$stamp && chmod --reference=$APP/main.py $APP/main.py.new && mv $APP/main.py.new $APP/main.py"
echo "Arquivo trocado (backup: main.py.bak-$stamp)."

# 5) Reinício: encerra só o PID; o watchdog sobe a versão nova
wait_healthy() {
  for _ in $(seq 1 24); do
    sleep 5
    pid=$(remote "pgrep -f '$PGREP' || true")
    code=$(remote "curl -s -o /dev/null -w '%{http_code}' http://localhost:8000/ || true")
    [ -n "$pid" ] && [ "$pid" != "$1" ] && [ "$code" = "200" ] && return 0
  done
  return 1
}
remote "kill $old_pid"
echo "Aguardando o watchdog (até 2 min)..."
if wait_healthy "$old_pid"; then
  echo "OK: API respondendo 200 com a versão nova."
else
  echo "FALHOU: restaurando o backup..."
  remote "cp -p $APP/main.py.bak-$stamp $APP/main.py"
  if wait_healthy ""; then die "implantação revertida; a API voltou com a versão antiga"; fi
  die "a API não voltou nem após o rollback: verifique o celular manualmente"
fi
