Run / debug instructions (development)

1) Install dependencies (using Bundler):

```bash
gem install bundler
bundle install
```

2) Set Telegram token (example):

```bash
export TELEGRAM_BOT_TOKEN="<your_bot_token_here>"
```

3) Start the bot:

```bash
# simple run
ruby bot_spesa.rb

# or via bundler
bundle exec ruby bot_spesa.rb
```

4) Debug from VS Code

- Use the `.vscode/launch.json` configurations added to the workspace.
- Ensure `gem 'debug'` is installed (`bundle install`) and select the "Debug Bot (rdbg + bundler)" configuration.

Troubleshooting tips:
- If you get "Token not found" error, verify `TELEGRAM_BOT_TOKEN` or the `config` table in `spesa.db`.
- If a gem fails to install (native extension), install system deps (e.g., `libsqlite3-dev` on Debian/Ubuntu).
- To inspect the DB quickly, open `spesa.db` with the SQLite viewer extension or `sqlite3 spesa.db`.

Product scan rollback

The Open Food Facts/Yuka insertion flow does not change the database schema. To disable the server endpoint persistently:

```bash
sqlite3 "$HOME/termux-home/spesa/spesa.db" \
	"INSERT OR REPLACE INTO config (key, value) VALUES ('product_scan_enabled', 'false');"
```

Set the same key to `true` to enable it again. If the key is absent, the feature is enabled by default.

To build an APK with the previous insertion dialog and no product scan button:

```bash
cd apk
./gradlew assembleDebug -PPRODUCT_SCAN_ENABLED=false
```

Open Food Facts requires an identifying User-Agent. Configure it once in the existing `config` table on the production shell:

```bash
sqlite3 "$HOME/termux-home/spesa/spesa.db" \
	"INSERT OR REPLACE INTO config (key, value) VALUES ('open_food_facts_user_agent', 'BotSpesa/1.1 (contact@example.com)');"
```

Replace `contact@example.com` with a monitored contact address. The value persists across reboots and is read by the API server for every Open Food Facts request.

5) Production boot chain (Termux, versioned)

Keep boot logic versioned in this repo and deploy only symlinks to `.termux/boot`.

Versioned files:
- `termux_boot/start-services`
- `termux_boot/90-runit-guard.sh`
- `10-daze-start` should be owned by the Daze repository and linked from there.

Deploy links (run on production shell):

```bash
sh /data/data/com.termux/files/home/spesa/scripts/deploy_termux_boot_links.sh
```

If Daze is in a non-default path, set it explicitly:

```bash
DAZE_REPO_DIR=/data/data/com.termux/files/home/<daze-repo> sh /data/data/com.termux/files/home/spesa/scripts/deploy_termux_boot_links.sh
```

Notes:
- `.termux/boot` should contain symlinks to repo files, not ad-hoc copies.
- Backup files left executable in `.termux/boot` (for example `*.bak`) are unsafe because Termux:Boot may execute them too; the deploy script strips execute bits from common backup suffixes and warns about any other extra executable files.
- `start-services` is the canonical bootstrap.
- `90-runit-guard.sh` is additive and short-lived (default window: 90s), used to mitigate boot races.
- Duplicate `runsvdir` processes are filtered by matching the expected `SVDIR` argument, not by blindly keeping the first PID.
- `10-daze-start` should be symlinked to the Daze repository source file.

6) HTTPS for the PWA (DuckDNS + acme.sh + Puma)

Service workers, PWA install and camera access require HTTPS. `api_server.rb` keeps plain HTTP on 4568 for the Android app and, when a certificate is present in `certs/`, also serves HTTPS on 4443 (`SPESA_HTTPS_PORT`). Without a certificate it starts HTTP-only, exactly as before.

One-time setup on the production shell:

1. Create a subdomain on duckdns.org and note the token.
2. Find the A51 Tailscale IP (Tailscale app, `100.x.y.z`).
3. Run:

```bash
cd /data/data/com.termux/files/home/spesa
DUCKDNS_TOKEN=<token> sh scripts/setup_https_duckdns.sh <subdomain> <tailscale_ip>
```

The script checks that Puma has SSL support, points `<subdomain>.duckdns.org` to the Tailscale IP, installs acme.sh (with its own cron entry), issues a Let's Encrypt certificate via DNS challenge and copies it to `certs/` (gitignored). It then restarts only the API (`check_spesa.sh restart-api`), the same command acme.sh runs after each automatic renewal.

Notes:
- The name resolves to a Tailscale IP, so the API is reachable only from devices in the tailnet.
- The DuckDNS token is stored by acme.sh in `~/.acme.sh/account.conf`, not in the repo.
- If a router/DNS filters names resolving to private IPs (DNS rebinding protection), set global nameservers in the Tailscale admin DNS settings.
- Check renewal status: `~/.acme.sh/acme.sh --list`.

Optional: users without Tailscale. Create a second DuckDNS name, forward TCP 4443 on the router to the A51 and re-run the setup with it as third argument (`-` skips the Tailscale IP step):

```bash
DUCKDNS_TOKEN=<token> sh scripts/setup_https_duckdns.sh <subdomain> - <public_subdomain>
```

The certificate then covers both names, and a cron entry (every 5 minutes, `--aggiorna-ip`) keeps the public name on the home IP, which changes every 24 hours; changes and errors go to `duckdns.log`. Only expose 4443, never the plain HTTP port. Many routers cannot reach their own public IP from inside the LAN (no NAT loopback), so from the home Wi-Fi the public name would not open. Fix it with a split-horizon DNS on the A51 itself (needs root, port 53):

```bash
sh scripts/dns_locale.sh start <a51_lan_ip> <public_subdomain>.duckdns.org <tailscale_subdomain>.duckdns.org
```

It answers the LAN IP for the app names and forwards everything else to 1.1.1.1/8.8.8.8; `check_spesa.sh` restarts it by itself (`dns_locale.sh ensure`). Then set the A51 as primary DNS (and `1.1.1.1` as secondary) in the router, where it can be set: on the Huawei H153-381 only in the APN profile ("set DNS servers manually"), not in the DHCP page. The router keeps using the last DNS that answered, so if the A51 Wi-Fi is unstable it may stay on `1.1.1.1` for a few minutes and the public name will not open from home; a wired connection avoids this. Also give the A51 a fixed IP-MAC reservation (the MAC differs per Wi-Fi network, 2.4 vs 5 GHz) and add the public origin to `ORIGINI_AMMESSE` of the Altervista site if the PWA must reach it. See `documenti/ARCHITETTURA_ACCESSO_E_RESILIENZA.md`.
