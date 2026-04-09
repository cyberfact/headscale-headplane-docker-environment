# headscale-setup

Automatisiertes Setup-Script für **Headscale** (selbst gehosteter Tailscale Control Server) mit **Headplane** (Web UI) als Docker Stack – optimiert für den Betrieb hinter einem Reverse Proxy (z.B. Caddy auf OPNsense).

---

## Inhaltsverzeichnis

1. [Architektur & Konzept](#architektur--konzept)
2. [Voraussetzungen](#voraussetzungen)
3. [Bekannte Inkompatibilitäten](#bekannte-inkompatibilitäten)
4. [Installation](#installation)
5. [Caddy Konfiguration](#caddy-konfiguration-opnsense)
6. [Erster Login in Headplane](#erster-login-in-headplane)
7. [User & Clients verbinden](#user--clients-verbinden)
8. [Subnet Router einrichten](#subnet-router-einrichten)
9. [Exit Node einrichten](#exit-node-einrichten)
10. [Nützliche Befehle](#nützliche-befehle)
11. [Neuinstallation / Reset](#neuinstallation--reset)
12. [Troubleshooting](#troubleshooting)
13. [Technische Details](#technische-details)

---

## Architektur & Konzept

```
[Client-Gerät]                    [Dein Server]
  └─ Tailscale Client               ├─ Docker: Headscale  ← Control Server (Manager)
       └── Internet (verschlüsselt) ─► ├─ Docker: Headplane ← Web UI
                                       └─ Tailscale Client  ← Subnet Router
                                            └─► [192.168.x.0/24] lokales Netz
```

**Wichtige Begriffe:**

| Begriff | Erklärung |
|---|---|
| **Headscale** | Der Control Server – verwaltet welche Clients sich verbinden dürfen |
| **Headplane** | Web UI für Headscale – Maschinen, User, DNS, ACL verwalten |
| **Tailscale Client** | Der VPN-Client – muss auf jedem Gerät installiert sein das am VPN teilnimmt |
| **Subnet Router** | Ein Tailscale-Client der ein lokales Netz ins Tailnet freigibt |
| **Exit Node** | Ein Tailscale-Client über den der gesamte Internet-Traffic geleitet wird |

> ⚠️ Headscale ist nur der **Manager** – er ist selbst kein VPN-Teilnehmer!
> Für den Subnet Router muss zusätzlich ein Tailscale-Client auf dem Server installiert werden.

---

## Voraussetzungen

| Anforderung | Mindestversion |
|---|---|
| Linux (Debian/Ubuntu empfohlen) | – |
| Docker | 24.x+ |
| Docker Compose Plugin | v2.x+ |
| openssl | beliebig |

```bash
# Docker installieren (falls noch nicht vorhanden)
curl -fsSL https://get.docker.com | sh
```

---

## Bekannte Inkompatibilitäten

> ⚠️ **Headscale 0.27.0+ / 0.28.0 ist mit Headplane aktuell inkompatibel!**
> (Stand: April 2026 – GitHub Issue [tale/headplane #432](https://github.com/tale/headplane/issues/432))
>
> Das Script pinnt Headscale deshalb auf Version **0.26.0** und Headplane auf **0.6.1**.
> Sobald Headplane Kompatibilität mit neueren Versionen ankündigt, wird das Script aktualisiert.

---

## Installation

```bash
# Mit deiner Headscale-Domain (WICHTIG: headscale.domain.de – nicht headplane!)
sudo bash setup.sh https://headscale.deine-domain.de
```

Am Ende des Scripts wird der **API Key für den Headplane Login** direkt in der Konsole angezeigt – und zusätzlich unter `/opt/headscale/.env` gespeichert.

### Verzeichnisstruktur nach dem Setup

```
/opt/headscale/
├── docker-compose.yml
├── .env                          ← API Key (chmod 600)
├── config/
│   ├── headscale/
│   │   └── config.yaml           ← Headscale Konfiguration
│   └── headplane/
│       └── config.yaml           ← Headplane Konfiguration (chmod 600)
└── data/
    ├── headscale/                 ← SQLite DB, Noise Keys (persistent)
    └── headplane/                 ← Sessions (persistent)
```

### Ports

| Port | Protokoll | Dienst | Beschreibung |
|---|---|---|---|
| `8080` | TCP | Headscale | Reverse Proxy → Headscale Control |
| `5000` | TCP | Headplane | Reverse Proxy → Headplane Web UI |
| `3478` | UDP | STUN | Direkt in Firewall öffnen (kein Proxy!) |

---

## Caddy Konfiguration (OPNsense)

Zwei separate Domains – eine für Headscale (Clients), eine für Headplane (Web UI):

```caddy
# Headscale – Tailscale-Clients verbinden sich hier
headscale.deine-domain.de {
    reverse_proxy <server-ip>:8080 {
        header_up Host {host}
        header_up X-Real-IP {remote_host}
        header_up X-Forwarded-For {remote_host}
        header_up X-Forwarded-Proto {scheme}
    }
}

# Headplane – Web UI (nur für den Admin)
headplane.deine-domain.de {
    reverse_proxy <server-ip>:5000
}
```

> ⚠️ Der STUN-Port `3478/UDP` muss direkt in der OPNsense-Firewall geöffnet werden – **nicht** über Caddy proxen.

> ⚠️ **NAT Hairpinning:** Wenn Headscale und Caddy im selben Netz laufen, ist `headscale.domain.de` vom Server selbst nicht erreichbar. In diesem Fall `tailscale up` mit `--login-server=http://localhost:8080` ausführen.

### DNS-Einträge

```
headscale.deine-domain.de  →  <server-ip>
headplane.deine-domain.de  →  <server-ip>
```

---

## Erster Login in Headplane

1. Browser öffnen: `https://headplane.deine-domain.de/admin`
2. Den API Key aus der Konsole oder aus `/opt/headscale/.env` kopieren:
   ```bash
   cat /opt/headscale/.env
   ```
3. Key im Login-Screen einfügen und bestätigen

---

## User & Clients verbinden

### User anlegen

In Headplane → Tab **Users** → `Add a new user`

### Pre-Auth-Key generieren

In Headplane → Tab **Users** → `...` neben dem User → **Pre-Auth Keys** → `Create`

Oder per CLI:
```bash
# User-ID herausfinden
docker exec headscale headscale users list

# Pre-Auth-Key erstellen (mit User-ID, nicht Name!)
docker exec headscale headscale preauthkeys create --user 1 --reusable --expiration 24h
```

### Windows-Client verbinden

1. Tailscale installieren: https://tailscale.com/download/windows
2. PowerShell als **Administrator** öffnen:

```powershell
tailscale up --login-server=https://headscale.deine-domain.de --authkey=<pre-auth-key>
```

### Linux-Client verbinden

```bash
curl -fsSL https://tailscale.com/install.sh | sh
tailscale up --login-server=https://headscale.deine-domain.de --authkey=<pre-auth-key>
```

### macOS / iOS / Android

Tailscale App installieren → Server-URL auf `https://headscale.deine-domain.de` setzen → Pre-Auth-Key eingeben.

> Der Pre-Auth-Key in Headscale 0.26.0 hat **kein** `hskey-auth-` Präfix – das ist normal!

---

## Subnet Router einrichten

Ein Subnet Router gibt ein lokales Netzwerk für alle Tailscale-Clients frei. Der Headscale-Server selbst eignet sich ideal dafür.

### Schritt 1 – IP-Forwarding aktivieren

```bash
echo 'net.ipv4.ip_forward = 1' | sudo tee -a /etc/sysctl.conf
echo 'net.ipv6.conf.all.forwarding = 1' | sudo tee -a /etc/sysctl.conf
sudo sysctl -p
```

### Schritt 2 – Tailscale Client auf dem Server installieren

```bash
curl -fsSL https://tailscale.com/install.sh | sh
```

### Schritt 3 – Pre-Auth-Key generieren

```bash
docker exec headscale headscale preauthkeys create --user 1 --reusable --expiration 9999h
```

### Schritt 4 – Server als Subnet Router verbinden

```bash
# WICHTIG: --login-server mit localhost da NAT Hairpinning sonst blockiert
tailscale up \
  --login-server=http://localhost:8080 \
  --authkey=<pre-auth-key> \
  --advertise-routes=192.168.50.0/24 \
  --accept-routes
```

### Schritt 5 – Route in Headplane freischalten

Headplane → **Machines** → Server (`...`) → **Edit route settings** → `192.168.50.0/24` → **Approve** ✅

### Schritt 6 – Clients die Route nutzen lassen

**Windows:**
```powershell
tailscale up --accept-routes --login-server=https://headscale.deine-domain.de
```

**Linux:**
```bash
tailscale up --accept-routes --login-server=https://headscale.deine-domain.de
```

### Verbindung testen

```powershell
# Gerät im Subnetz anpingen
ping 192.168.50.1
```

---

## Exit Node einrichten

Ein Exit Node leitet den **gesamten** Internet-Traffic eines Clients über den Server. Nützlich z.B. im öffentlichen WLAN.

### Server als Exit Node konfigurieren

```bash
tailscale up \
  --login-server=http://localhost:8080 \
  --authkey=<pre-auth-key> \
  --advertise-routes=192.168.50.0/24 \
  --advertise-exit-node \
  --accept-routes
```

### Exit Node in Headplane freischalten

Headplane → **Machines** → Server (`...`) → **Edit route settings** → Exit Node → **Approve** ✅

### Exit Node auf Client aktivieren

**Windows (PowerShell als Admin):**
```powershell
# Tailscale IP des Servers herausfinden
tailscale status

# Exit Node aktivieren
tailscale up --exit-node=<tailscale-ip-des-servers> --accept-routes --login-server=https://headscale.deine-domain.de
```

**Exit Node deaktivieren:**
```powershell
tailscale up --exit-node= --login-server=https://headscale.deine-domain.de
```

---

## Nützliche Befehle

```bash
# Logs live verfolgen
docker compose -f /opt/headscale/docker-compose.yml logs -f

# Stack neu starten
docker compose -f /opt/headscale/docker-compose.yml restart

# Stack stoppen / starten
docker compose -f /opt/headscale/docker-compose.yml down
docker compose -f /opt/headscale/docker-compose.yml up -d

# Images updaten
docker compose -f /opt/headscale/docker-compose.yml pull
docker compose -f /opt/headscale/docker-compose.yml up -d

# API Key anzeigen
cat /opt/headscale/.env

# Neuen API Key generieren
docker exec headscale headscale apikeys create | tail -n1

# Alle Nodes auflisten
docker exec headscale headscale nodes list

# Alle User auflisten
docker exec headscale headscale users list

# Tailscale Status auf dem Server
tailscale status

# Tailscale IP des Servers
tailscale ip
```

---

## Neuinstallation / Reset

```bash
cd /opt/headscale

# Stack stoppen
docker compose down

# Daten zurücksetzen (ACHTUNG: löscht alle Nodes, Keys, User!)
rm -rf /opt/headscale/data

# Neu aufsetzen
sudo bash setup.sh https://headscale.deine-domain.de
```

---

## Troubleshooting

**Headscale startet nicht / nicht healthy**
```bash
docker logs headscale
```
Häufige Ursache: `server_url` in `config.yaml` nicht erreichbar oder falsches Format (`https://` nicht vergessen).

**Headplane zeigt "API key was not found"**
```bash
# Aktuellen Key prüfen
cat /opt/headscale/.env

# Keys in der Datenbank prüfen
docker exec headscale headscale apikeys list

# Neuen Key generieren
NEW_KEY=$(docker exec headscale headscale apikeys create | tail -n1 | tr -d '[:space:]')
echo $NEW_KEY
```

**ConfigError beim Start von Headplane**
```bash
docker logs headplane
# Häufigste Ursachen:
# - cookie_secret nicht exakt 32 Zeichen
# - Fehlende Pflichtfelder in config.yaml
```

**DNS-Tab zeigt "TypeError: Cannot convert undefined or null to object"**

Die `nameservers.split` Map fehlt in der Headscale config.yaml.
Korrekte Struktur für Headscale 0.26.0:
```yaml
dns:
  nameservers:
    global:
      - "1.1.1.1"
    split: {}    # ← muss unter nameservers stehen, nicht auf dns-Ebene!
```

Außerdem muss die Config für Headplane beschreibbar sein:
```bash
chmod 666 /opt/headscale/config/headscale/config.yaml
```

**`tailscale up` hängt ohne Ausgabe**

NAT Hairpinning Problem – der Server kann seine eigene externe Domain nicht erreichen.
Lösung: `--login-server=http://localhost:8080` statt der externen Domain verwenden.

**`tailscale up` Fehler: "requires mentioning all non-default flags"**

Tailscale zeigt den korrekten Befehl direkt an – einfach den vorgeschlagenen Befehl ausführen:
```powershell
tailscale up --accept-routes --login-server=https://headscale.deine-domain.de
```

**Pre-Auth-Key Fehler: "invalid argument for --user flag"**

In Headscale 0.26.0 braucht `--user` die **User-ID** (Zahl), nicht den Namen:
```bash
docker exec headscale headscale users list   # ID herausfinden
docker exec headscale headscale preauthkeys create --user 1 --reusable --expiration 24h
```

**STUN funktioniert nicht**

Port `3478/UDP` in der OPNsense-Firewall direkt öffnen – nicht über Caddy proxen.

---

## Technische Details

### Warum Docker Socket statt Unix Socket?

Headplane benötigt den Docker Socket (`/var/run/docker.sock`) um Headscale zu steuern (Container neu starten nach Config-Änderungen). Der Headscale Unix Socket allein reicht für die vollständige Integration nicht aus.

### Warum Bind Mounts statt Docker Volumes?

Docker Volumes können bei `docker compose down -v` versehentlich gelöscht werden. Bind Mounts unter `/opt/headscale/data/` sind transparent, jederzeit einsehbar und bleiben bei jedem Stack-Neustart erhalten.

### Warum `listen_addr: 0.0.0.0` in Headscale?

Headplane kommuniziert intern mit der Headscale API über das Docker-Netzwerk. Mit `127.0.0.1` wäre die API nur lokal im Container erreichbar – Headplane könnte den API Key dann nicht validieren.

### Warum `localhost:8080` für den Subnet Router?

Headscale und der Tailscale-Client laufen auf demselben Server. Da Caddy die TLS-Terminierung übernimmt, ist `https://headscale.domain.de` vom Server selbst nicht erreichbar (NAT Hairpinning). Der direkte Zugriff auf `localhost:8080` umgeht dieses Problem.

---

## Lizenz

MIT License – freie Nutzung, Weitergabe und Anpassung erlaubt.
