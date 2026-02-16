#!/bin/bash
# Idempotent post-install for fresh omarchy
# Geared for Framework Desktop (Ryzen AI Max+ 395) + LG Ultrafine

set -euo pipefail

echo "🚀 Starting omarchy-post-install..."

# =============================================================================
# 1. Brightness Control (ddcutil + LG Ultrafine DDC/CI)
# =============================================================================
NEEDS_REBOOT=false
if [ -f ~/.local/bin/brightness ]; then
  echo "✅ Brightness script already exists."
else
  NEEDS_REBOOT=true
  echo "📺 Setting up ddcutil brightness control..."
  echo "🔒 This step needs sudo for system config."
  sudo -v

  if ! pacman -Q ddcutil &>/dev/null; then
    sudo pacman -S --noconfirm --needed ddcutil
  fi

  # i2c permissions for non-root DDC/CI access
  sudo groupadd -f i2c
  sudo usermod -aG i2c "$USER"
  if ! lsmod | grep -q i2c_dev; then
    sudo modprobe i2c-dev
  fi
  if [ ! -f /etc/modules-load.d/i2c.conf ]; then
    echo "i2c-dev" | sudo tee /etc/modules-load.d/i2c.conf >/dev/null
  fi

  # Detect I2C bus (use sudo — group membership is not active until re-login)
  BUS=$(sudo ddcutil detect --brief 2>/dev/null | grep -oP 'I2C bus:\s+/dev/i2c-\K[0-9]+' | head -n1 || true)
  if [ -z "$BUS" ]; then
    echo "⚠️  Primary detection failed, scanning all I2C buses..."
    for dev in /dev/i2c-*; do
      busnum=${dev#/dev/i2c-}
      if sudo ddcutil --bus "$busnum" getvcp 10 &>/dev/null; then
        BUS="$busnum"
        break
      fi
    done
  fi
  if [ -z "$BUS" ]; then
    echo "❌ No DDC/CI display found. Check USB-C cable, reboot, then run 'sudo ddcutil detect'."
    exit 1
  fi
  echo "✅ Detected I2C bus: $BUS"

  # Create brightness script
  mkdir -p ~/.local/bin
  cat > ~/.local/bin/brightness <<EOF
#!/bin/bash
# Sets LG Ultrafine brightness (default 30%, or pass arg: brightness 60)
ddcutil --bus $BUS setvcp 10 "\${1:-30}"
EOF
  chmod +x ~/.local/bin/brightness

  echo "✅ Brightness script ready! Run 'brightness' or 'brightness 50'."
fi

# =============================================================================
# Ensure ~/.local/bin is in PATH and add exports to .bashrc
# =============================================================================
MARKER="# Added by post-install.sh"
if ! grep -q "$MARKER" ~/.bashrc 2>/dev/null; then
  mkdir -p ~/.local/bin
  cat >> ~/.bashrc <<'BASHRC'


# Added by post-install.sh
export PATH="$HOME/.local/bin:$PATH"
export ERL_AFLAGS="-kernel shell_history enabled"
BASHRC
fi

# =============================================================================
# Apps
# =============================================================================
DEV_APPS=()
pacman -Q claude-code &>/dev/null || DEV_APPS+=(claude-code)
pacman -Q zed &>/dev/null || DEV_APPS+=(zed)
pacman -Q sublime-text-4 &>/dev/null || DEV_APPS+=(sublime-text-4)

if [ ${#DEV_APPS[@]} -gt 0 ]; then
  echo "📦 Installing apps..."
  sudo pacman -S --noconfirm --needed "${DEV_APPS[@]}"
  echo "✅ Apps installed!"
else
  echo "✅ Apps already installed."
fi

# =============================================================================
# Docker DB: Postgres → pgvector
# =============================================================================
if docker inspect postgres18 &>/dev/null && \
   docker inspect --format '{{.Config.Image}}' postgres18 2>/dev/null | grep -q pgvector; then
  echo "✅ pgvector already running."
  PGVECTOR_INSTALLED=false
else
  echo "🐳 Setting up pgvector (Postgres with vector extensions)..."
  PGVECTOR_INSTALLED=true
  # Clean up any existing postgres18 container
  docker stop postgres18 2>/dev/null || true
  docker rm postgres18 2>/dev/null || true

  # Launch pgvector with same config as omarchy-install-docker-dbs PostgreSQL + persistent volume
  docker run -d \
    --restart unless-stopped \
    -p "127.0.0.1:5432:5432" \
    --name=postgres18 \
    -e POSTGRES_HOST_AUTH_METHOD=trust \
    -v postgres_data:/var/lib/postgresql \
    pgvector/pgvector:pg18-trixie

  # Wait for Postgres to accept connections
  echo "⏳ Waiting for Postgres to be ready..."
  PGREADY=false
  for i in $(seq 1 30); do
    if psql -h localhost -U postgres -c "SELECT 1" &>/dev/null; then
      PGREADY=true
      break
    fi
    sleep 1
  done

  if [ "$PGREADY" = true ]; then
    echo "✅ pgvector ready!"
  else
    echo "❌ Postgres failed to start. Check: docker logs postgres18"
    exit 1
  fi
fi

# =============================================================================
# 1Password SSH Agent + Chromium Extension
# =============================================================================
AGENT_TOML=~/.config/1Password/ssh/agent.toml

if grep -q 'vault = "ByteJoy"' "$AGENT_TOML" 2>/dev/null; then
  echo "✅ 1Password already configured."
else
  echo ""
  echo "🔑 1Password SSH Agent"
  echo "  Please enable the SSH agent in 1Password:"
  echo "    1Password > Settings > Developer > Turn on 'SSH Agent'"
  echo ""
  echo "  Opening 1Password now..."
  1password &>/dev/null &
  disown
  read -rp "  Press Enter when done. "

  # Add ByteJoy vault to SSH agent config
  mkdir -p "$(dirname "$AGENT_TOML")"
  cat >> "$AGENT_TOML" <<'TOML'

[[ssh-keys]]
vault = "ByteJoy"
TOML
  echo "✅ 1Password SSH agent configured."

  # 1Password Chromium Extension
  echo ""
  echo "🔐 1Password Chromium Extension"
  echo "  This will open Chromium to the 1Password extension page in the Chrome Web Store."
  read -rp "  Install 1Password extension? [Y/n] " chrome_answer
  chrome_answer=${chrome_answer:-Y}

  if [[ "${chrome_answer,,}" =~ ^y ]]; then
    echo "🌐 Opening Chromium to 1Password extension page..."
    chromium --new-window \
      "https://chromewebstore.google.com/detail/1password-%E2%80%93-password-manag/aeblfdkhhhdcdjpifhhbdiojplfjncoa" &>/dev/null &
    disown
    echo "✅ Click 'Add to Chrome' in the store page to finish."
  else
    echo "⏭️  Skipping 1Password extension."
  fi
fi

# =============================================================================
# Done!
# =============================================================================
echo ""
echo "🎉 Post-install complete!"
if [ "$PGVECTOR_INSTALLED" = true ] || [ "$NEEDS_REBOOT" = true ]; then
  echo ""
  echo "  Test commands:"
  if [ "$PGVECTOR_INSTALLED" = true ]; then
    echo "    psql -h localhost -U postgres"
  fi
  if [ "$NEEDS_REBOOT" = true ]; then
    echo "    brightness 50            — set monitor to 50%"
    echo ""
    echo "  💡 Add to Hyprland: bind = SUPER, B, exec, brightness"
    echo "     Edit: ~/.config/hypr/bindings.conf"
  fi
fi

if [ "$NEEDS_REBOOT" = true ]; then
  echo ""
  echo "  ⚠️  Log out/in (or reboot) for i2c group membership to take effect."
  echo ""
  read -rp "  Reboot now? [y/N] " reboot_answer
  if [[ "${reboot_answer,,}" =~ ^y ]]; then
    omarchy-cmd-reboot
  fi
fi
