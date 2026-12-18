#!/usr/bin/env bash
# VisionClaude on an Ubuntu VPS (24.04).
# Run as root:  bash vps-setup.sh
#
# Installs Tailscale, Bun, Claude Code and the VisionClaude channel for a
# dedicated "visionclaude" user, keeps Claude running in tmux via systemd,
# and opens port 18790 ONLY on the Tailscale interface.
set -euo pipefail

REPO="${REPO:-https://github.com/LucasAriatti/visionclaude.git}"
APP_USER="visionclaude"
HOME_DIR="/home/${APP_USER}"
PORT=18790

say() { printf '\n\033[1;33m==> %s\033[0m\n' "$*"; }

[ "$(id -u)" -eq 0 ] || { echo "Run as root"; exit 1; }

say "System packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq curl git tmux unzip ufw ca-certificates >/dev/null

say "User ${APP_USER}"
id "${APP_USER}" &>/dev/null || useradd -m -s /bin/bash "${APP_USER}"

say "Tailscale"
command -v tailscale >/dev/null || curl -fsSL https://tailscale.com/install.sh | sh
systemctl enable --now tailscaled

say "Bun, Claude Code and VisionClaude (as ${APP_USER})"
sudo -iu "${APP_USER}" bash <<EOF
set -euo pipefail
export PATH="\$HOME/.bun/bin:\$HOME/.local/bin:\$PATH"
command -v bun >/dev/null || curl -fsSL https://bun.sh/install | bash
command -v claude >/dev/null || curl -fsSL https://claude.ai/install.sh | bash
grep -q '.bun/bin' ~/.bashrc || echo 'export PATH="\$HOME/.bun/bin:\$HOME/.local/bin:\$PATH"' >> ~/.bashrc

if [ -d ~/visionclaude/.git ]; then git -C ~/visionclaude pull -q; else git clone -q "${REPO}" ~/visionclaude; fi
(cd ~/visionclaude/ClaudeVision/channel && bun install --no-summary)

# Claude runs from its own folder so the repo's Windows .mcp.json is not used.
mkdir -p ~/workspace ~/.claude
cat > ~/workspace/.mcp.json <<JSON
{
  "mcpServers": {
    "visionclaude": {
      "command": "\$HOME/.bun/bin/bun",
      "args": ["run", "\$HOME/visionclaude/ClaudeVision/channel/server.ts"]
    }
  }
}
JSON

# Nobody watches this terminal: only allow VisionClaude's own tools and
# reading the images the phone sends. Widen this list deliberately.
[ -f ~/.claude/settings.json ] || cat > ~/.claude/settings.json <<JSON
{
  "permissions": {
    "allow": [
      "mcp__visionclaude__*",
      "Read(~/.claude/channels/visionclaude/**)"
    ]
  }
}
JSON

cat > ~/start-visionclaude.sh <<'SH'
#!/usr/bin/env bash
export PATH="\$HOME/.bun/bin:\$HOME/.local/bin:\$PATH"
cd "\$HOME/workspace"
while true; do
  claude --dangerously-load-development-channels "server:visionclaude"
  echo "claude exited; restarting in 5s (Ctrl-C to stop)"; sleep 5
done
SH
chmod +x ~/start-visionclaude.sh
EOF

say "systemd service (tmux session 'visionclaude')"
cat > /etc/systemd/system/visionclaude.service <<EOF
[Unit]
Description=VisionClaude (Claude Code + channel) in tmux
After=network-online.target tailscaled.service
Wants=network-online.target

[Service]
Type=forking
User=${APP_USER}
WorkingDirectory=${HOME_DIR}
ExecStart=/usr/bin/tmux new-session -d -s visionclaude ${HOME_DIR}/start-visionclaude.sh
ExecStop=/usr/bin/tmux kill-session -t visionclaude
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable visionclaude.service >/dev/null

say "Firewall: SSH open, ${PORT} only via Tailscale"
ufw allow OpenSSH >/dev/null
ufw allow in on tailscale0 to any port ${PORT} proto tcp >/dev/null
ufw --force enable >/dev/null
ufw status | sed 's/^/   /'

say "Done. Next steps (interactive, once):"
cat <<EOF
  1) tailscale up                       # open the link it prints, same account as the iPhone
  2) systemctl start visionclaude
  3) sudo -iu ${APP_USER} tmux attach -t visionclaude
       - log in to Claude (open the link it shows), accept the prompts
       - detach with Ctrl-b then d  (Claude keeps running)
  4) tailscale ip -4                    # put this IP as Host in the iPhone app
     Token: sudo -u ${APP_USER} cat ${HOME_DIR}/.claude/channels/visionclaude/.channel-token
EOF
