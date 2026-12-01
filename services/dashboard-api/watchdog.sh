#!/bin/bash

URL="http://localhost:8000"
APP_DIR="/home/devops/apps/healthcheck"
LOG="$APP_DIR/watchdog.log"

# Verifica se a aplicação responde
if curl -s -o /dev/null -w "%{http_code}" "$URL" | grep -q "200"; then
    echo "$(date): OK, aplicação respondendo" >> "$LOG"
else
    echo "$(date): FALHA detectada, reiniciando aplicação" >> "$LOG"
    cd "$APP_DIR"
    source venv/bin/activate
    nohup uvicorn main:app --host 0.0.0.0 --port 8000 > app.log 2>&1 &
fi
