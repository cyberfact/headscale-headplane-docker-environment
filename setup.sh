#!/bin/bash
# ============================================================
#  Headscale + Headplane – Setup Script (Production)
#
#  Fixes gegenüber früheren Versionen:
#  - Headscale auf 0.26.0 gepinnt (latest/0.28.0 ist mit
#    Headplane inkompatibel – GitHub Issue #432)
#  - Docker Socket statt Unix Socket für Integration
#  - Korrekte Headplane config.yaml Struktur
#  - cookie_secret exakt 32 Zeichen
#  - data_path für Headplane Datenpersistenz
#  - Alle Volumes als Bind Mounts (kein Datenverlust)
#
#  Verwendung:
#    sudo bash setup.sh
#    sudo bash setup.sh https://headscale.deine-domain.de
# ============================================================

set -e

# ── Farben ──────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m'

info()    { echo -e "${BLUE}[INFO]${NC}  $1"; }
success() { echo -e "${GREEN}[OK]${NC}    $1"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $1"; }
error()   { echo -e "${RED}[ERROR]${NC} $1"; exit 1; }
section() { echo -e "\n${BOLD}━━━  $1  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"; }

# ── Pfade ───────────────────────────────────────────────────
INSTALL_DIR="/opt/headscale"
CONFIG_HS="${INSTALL_DIR}/config/headscale"
CONFIG_HP="${INSTALL_DIR}/config/headplane"
DATA_HS="${INSTALL_DIR}/data/headscale"
DATA_HP="${INSTALL_DIR}/data/headplane"

# ── Domain (optional als Argument) ──────────────────────────
HEADSCALE_URL="${1:-https://headscale.deine-domain.de}"

# ============================================================
#  Voraussetzungen prüfen
# ============================================================
section "Voraussetzungen prüfen"

[[ $EUID -ne 0 ]] && error "Bitte als root ausführen: sudo bash setup.sh"
success "Root-Rechte vorhanden"

command -v docker &>/dev/null || error "Docker nicht gefunden."
success "Docker: $(docker --version)"

docker compose version &>/dev/null || error "Docker Compose Plugin nicht gefunden."
success "Docker Compose: $(docker compose version --short)"

command -v openssl &>/dev/null || error "openssl nicht gefunden: apt install openssl"
success "openssl vorhanden"

[[ -S /var/run/docker.sock ]] || error "/var/run/docker.sock nicht gefunden – ist Docker aktiv?"
success "Docker Socket vorhanden"

# ============================================================
#  Alten Stack stoppen & bereinigen
# ============================================================
section "Bereinigung"

if [[ -f "${INSTALL_DIR}/docker-compose.yml" ]]; then
  cd "${INSTALL_DIR}"
  docker compose down 2>/dev/null && success "Alte Container gestoppt" || true
fi

# Fälschlicherweise als Verzeichnis angelegte Config-Dateien entfernen
for f in "${CONFIG_HS}/config.yaml" "${CONFIG_HP}/config.yaml"; do
  if [[ -d "$f" ]]; then
    rm -rf "$f"
    warn "Verzeichnis entfernt: $f"
  fi
done

# ============================================================
#  Verzeichnisse anlegen
# ============================================================
section "Verzeichnisse anlegen"

mkdir -p "${CONFIG_HS}" "${CONFIG_HP}" "${DATA_HS}" "${DATA_HP}"

success "Verzeichnisstruktur:"
info "  ${CONFIG_HS}/   – Headscale Konfiguration"
info "  ${CONFIG_HP}/   – Headplane Konfiguration"
info "  ${DATA_HS}/     – Headscale Daten (SQLite DB, Keys)"
info "  ${DATA_HP}/     – Headplane Daten (Sessions)"

# ============================================================
#  Secrets generieren
# ============================================================
section "Secrets generieren"

# cookie_secret MUSS exakt 32 Zeichen lang sein → hex 16
COOKIE_SECRET=$(openssl rand -hex 16)
CHARS=${#COOKIE_SECRET}
success "Cookie Secret generiert (${CHARS} Zeichen)"

# ============================================================
#  docker-compose.yml schreiben
# ============================================================
section "docker-compose.yml erstellen"

cat > "${INSTALL_DIR}/docker-compose.yml" << 'EOF'
---
# ============================================================
#  Headscale + Headplane – Production Stack
#  - Headscale gepinnt auf 0.26.0 (0.28.0 inkompatibel!)
#  - TLS via Caddy auf OPNsense
#  - Login via Headscale API Key
# ============================================================

services:

  # ── Headscale ─────────────────────────────────────────────
  headscale:
    image: headscale/headscale:0.26.0
    container_name: headscale
    restart: unless-stopped
    command: serve

    # Label damit Headplane den Container findet
    labels:
      me.tale.headplane.target: headscale

    volumes:
      - /opt/headscale/config/headscale/config.yaml:/etc/headscale/config.yaml
      - /opt/headscale/data/headscale:/var/lib/headscale

    ports:
      - "8080:8080"       # Caddy → Headscale
      - "3478:3478/udp"   # STUN  – direkt in Firewall öffnen

    networks:
      - headscale_net

    healthcheck:
      test: ["CMD", "headscale", "nodes", "list"]
      interval: 30s
      timeout: 10s
      retries: 3
      start_period: 15s

  # ── Headplane ─────────────────────────────────────────────
  headplane:
    image: ghcr.io/tale/headplane:0.6.1
    container_name: headplane
    restart: unless-stopped

    volumes:
      - /opt/headscale/config/headplane/config.yaml:/etc/headplane/config.yaml
      - /opt/headscale/config/headscale/config.yaml:/etc/headscale/config.yaml
      - /opt/headscale/data/headplane:/var/lib/headplane
      # Docker Socket für Integration (Headplane → Headscale Steuerung)
      - /var/run/docker.sock:/var/run/docker.sock:ro

    ports:
      - "5000:5000"       # Caddy → Headplane UI

    networks:
      - headscale_net

    depends_on:
      headscale:
        condition: service_healthy

# ── Netzwerk ──────────────────────────────────────────────
networks:
  headscale_net:
    driver: bridge
EOF

success "docker-compose.yml geschrieben"

# ============================================================
#  Headscale config.yaml schreiben
# ============================================================
section "Headscale config.yaml erstellen"

cat > "${CONFIG_HS}/config.yaml" << EOF
# ============================================================
#  Headscale – Konfiguration (Produktion)
#  Version: 0.26.0
# ============================================================

server_url: "${HEADSCALE_URL}"

# WICHTIG: 0.0.0.0 – nicht 127.0.0.1, sonst kann Headplane
# den API Key nicht validieren!
listen_addr: "0.0.0.0:8080"
grpc_listen_addr: "0.0.0.0:50443"
grpc_allow_insecure: true
metrics_listen_addr: "127.0.0.1:9090"

noise:
  private_key_path: "/var/lib/headscale/noise_private.key"

prefixes:
  v4: "100.64.0.0/10"
  v6: "fd7a:115c:a1e0::/48"
  allocation: sequential

derp:
  urls:
    - "https://controlplane.tailscale.com/derpmap/default"
  server:
    enabled: false
  auto_update_enabled: true
  update_frequency: "24h"

database:
  type: sqlite
  sqlite:
    path: "/var/lib/headscale/db.sqlite"
    write_ahead_log: true

dns:
  magic_dns: true
  base_domain: "vpn.intern"
  override_local_dns: true
  nameservers:
    global:
      - "1.1.1.1"
      - "8.8.8.8"
    split: {}
  search_domains: []
  extra_records: []

# ACL Policy – database Mode erlaubt Verwaltung über Headplane UI
policy:
  mode: database

# TLS wird von Caddy (OPNsense) übernommen
# WICHTIG: tls_cert_path und tls_key_path NICHT als leere Strings setzen
# – das verursacht einen TypeError im Headplane DNS-Tab!
# tls_cert_path: ""   ← NICHT setzen wenn kein TLS in Headscale
# tls_key_path: ""    ← NICHT setzen wenn kein TLS in Headscale

log:
  format: text
  level: info
EOF

success "Headscale config.yaml geschrieben"

# Headplane braucht Schreibzugriff auf die Headscale-Config für den DNS-Tab
chmod 666 "${CONFIG_HS}/config.yaml"
success "Headscale config.yaml beschreibbar gesetzt (666)"
info "  server_url:   ${HEADSCALE_URL}"
info "  listen_addr:  0.0.0.0:8080"

# ============================================================
#  Headplane config.yaml schreiben
# ============================================================
section "Headplane config.yaml erstellen"

cat > "${CONFIG_HP}/config.yaml" << EOF
# ============================================================
#  Headplane – Konfiguration
#  Generiert: $(date '+%Y-%m-%d %H:%M:%S')
# ============================================================

server:
  host: "0.0.0.0"
  port: 5000

  # Exakt 32 Zeichen – automatisch generiert
  cookie_secret: "${COOKIE_SECRET}"

  # false = kein HTTPS auf diesem Container (Caddy macht TLS)
  cookie_secure: false

  # Persistente Daten für Sessions
  data_path: "/var/lib/headplane"

headscale:
  url: "http://headscale:8080"
  config_path: "/etc/headscale/config.yaml"
  config_strict: false

# Docker Integration – Headplane steuert Headscale über Docker Socket
integration:
  docker:
    enabled: true
    container_name: "headscale"
    socket: "unix:///var/run/docker.sock"
EOF

chmod 600 "${CONFIG_HP}/config.yaml"
success "Headplane config.yaml geschrieben"

# ============================================================
#  Headscale starten
# ============================================================
section "Headscale starten"

cd "${INSTALL_DIR}"
docker compose up -d headscale

info "Warte auf Health Check (max. 90s)..."
RETRIES=18
until docker inspect --format='{{.State.Health.Status}}' headscale 2>/dev/null | grep -q "healthy"; do
  RETRIES=$((RETRIES - 1))
  if [[ $RETRIES -le 0 ]]; then
    echo ""
    error "Headscale nicht healthy nach 90s.\nPrüfe: docker logs headscale"
  fi
  echo -n "."
  sleep 5
done
echo ""
success "Headscale ist healthy!"

# ============================================================
#  API Key generieren
# ============================================================
section "API Key generieren"

info "Generiere Headscale API Key..."
API_KEY=$(docker exec headscale headscale apikeys create 2>/dev/null | tail -n1 | tr -d '[:space:]')

[[ -z "$API_KEY" ]] && error "Key-Generierung fehlgeschlagen. Prüfe: docker logs headscale"

# Sicherstellen dass der Key kein Sternchen enthält
if echo "$API_KEY" | grep -q '\*'; then
  error "API Key enthält Maskierung (*) – bitte manuell ausführen:\ndocker exec headscale headscale apikeys create"
fi

success "API Key generiert!"
info "  Länge: ${#API_KEY} Zeichen"

# Key in .env speichern
cat > "${INSTALL_DIR}/.env" << EOF
# Headscale API Key für Headplane Login
# Generiert: $(date '+%Y-%m-%d %H:%M:%S')
HEADPLANE_API_KEY=${API_KEY}
EOF
chmod 600 "${INSTALL_DIR}/.env"
success "API Key gespeichert: ${INSTALL_DIR}/.env"

# ============================================================
#  Headplane starten
# ============================================================
section "Headplane starten"

docker compose up -d headplane
info "Warte 5s auf Headplane..."
sleep 5

if docker logs headplane 2>&1 | grep -qi "ConfigError"; then
  warn "Fehler in Headplane-Logs:"
  docker logs headplane 2>&1 | grep -i "ConfigError" | head -5
else
  success "Headplane läuft ohne Config-Fehler"
fi

# ============================================================
#  Abschluss
# ============================================================
section "Status"

docker compose ps

echo ""
echo -e "${GREEN}${BOLD}════════════════════════════════════════════════════${NC}"
echo -e "${GREEN}${BOLD}  ✓  Setup abgeschlossen!${NC}"
echo -e "${GREEN}${BOLD}════════════════════════════════════════════════════${NC}"
echo ""
echo -e "  ${BOLD}Headscale:${NC}   http://<server-ip>:8080"
echo -e "  ${BOLD}Headplane:${NC}   http://<server-ip>:5000/admin"
echo ""
echo -e "${YELLOW}${BOLD}  ► API KEY FÜR HEADPLANE LOGIN:${NC}"
echo -e "  ${BOLD}${API_KEY}${NC}"
echo -e "${YELLOW}  → Diesen Key im Headplane Login-Screen eingeben!${NC}"
echo -e "${YELLOW}  → Auch gespeichert in: ${INSTALL_DIR}/.env${NC}"
echo ""
echo -e "  ${YELLOW}Caddy auf OPNsense:${NC}"
echo -e "    headscale.domain.de  →  <server-ip>:8080"
echo -e "    headplane.domain.de  →  <server-ip>:5000"
echo -e "    STUN UDP 3478        →  direkt in Firewall öffnen"
echo ""
echo -e "  ${YELLOW}Nächste Schritte nach dem Login:${NC}"
echo -e "  1. User anlegen:"
echo -e "     ${BOLD}docker exec headscale headscale users create mein-user${NC}"
echo -e "  2. Pre-Auth-Key für Clients:"
echo -e "     ${BOLD}docker exec headscale headscale preauthkeys create --user mein-user --reusable${NC}"
echo ""
echo -e "  ${BLUE}Nützliche Befehle:${NC}"
echo -e "    Logs:        ${BOLD}docker compose -f ${INSTALL_DIR}/docker-compose.yml logs -f${NC}"
echo -e "    API Key:     ${BOLD}cat ${INSTALL_DIR}/.env${NC}"
echo -e "    Neustart:    ${BOLD}docker compose -f ${INSTALL_DIR}/docker-compose.yml restart${NC}"
echo ""
