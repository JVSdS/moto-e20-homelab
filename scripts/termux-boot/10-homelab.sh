#!/data/data/com.termux/files/usr/bin/bash
termux-wake-lock
sleep 20
~/start-homelab.sh >> ~/boot.log 2>&1
