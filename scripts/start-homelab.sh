#!/data/data/com.termux/files/usr/bin/bash

echo "Verificando ponte de bateria..."
if ! pgrep -f "battery-bridge.sh" > /dev/null; then
    nohup ~/battery-bridge.sh > ~/battery-bridge.log 2>&1 &
    echo "  Ponte de bateria iniciada."
else
    echo "  Ponte de bateria já estava rodando."
fi

echo "Limpando sessões antigas do proot, se houver..."
pkill -f "proot.*rootfs=.*debian" 2>/dev/null
sleep 2

echo "Iniciando nova sessão persistente do proot..."
nohup proot-distro login debian -- bash -c '/root/start-all.sh; sleep infinity' > ~/proot-session.log 2>&1 &
sleep 5
echo "--- Log da sessão ---"
cat ~/proot-session.log
