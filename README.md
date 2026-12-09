# netmon

Ping monitor ISP → 1 Discord embed (live PATCH, message-id persist).

## Install (VPS)
```bash
git clone https://github.com/DanzzMa/netmon-is.git /opt/netmon
cd /opt/netmon
nano monitor.js   # edit CFG.targets[].host = IP yang reply ping dari VPS ini
DISCORD_WEBHOOK_URL='https://discord.com/api/webhooks/XXX/YYY' REPORT_INTERVAL_MS=10000 \
  pm2 start monitor.js --name netmon --interpreter node -- --loop
pm2 save
```

Tanpa root:
```bash
git clone https://github.com/DanzzMa/netmon-is.git ~/netmon
cd ~/netmon && nano monitor.js
DISCORD_WEBHOOK_URL='...' REPORT_INTERVAL_MS=10000 nohup node monitor.js --loop > netmon.log 2>&1 &
```

## Env
- `DISCORD_WEBHOOK_URL` (wajib)
- `REPORT_INTERVAL_MS` (default 60000, live 10s = 10000)

State: `data/webhook-state.json` (auto). Data: `data/samples.json`.
