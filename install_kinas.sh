#!/bin/bash
# KiNAS – Erstinstallation auf einem frischen Debian 13
#
#   sudo bash install_kinas.sh                       # installieren, aufrufender Benutzer wird Admin
#   sudo bash install_kinas.sh --admin max           # Benutzer „max“ wird Admin der Weboberfläche
#   sudo bash install_kinas.sh --no-kvm --no-docker  # weitere Optionen gehen an install.sh
#   sudo bash install_kinas.sh --yes                 # Haftungsausschluss/Warnung zur Vorabversion ohne Rückfrage akzeptieren
#   sudo bash install_kinas.sh --force               # trotz schwerer Konflikte (kein frisches Debian) installieren – auf eigenes Risiko
#
# Was dieses Skript tut – und nur das:
#   1. prüft: root, Debian, Internet; installiert fehlende Werkzeuge aus den Debian-Paketquellen
#   2. liest release.json aus github.com/reibbi/KiNAS (nur HTTPS) → KiNAS-Version für diese Debian-Version
#   3. lädt das Paket dieser Version (übersetzt, passend zu Python/Architektur) und prüft die KiNAS-SIGNATUR (Schlüssel unten fest eingetragen)
#      sowie die SHA-256-Prüfsumme JEDER Datei; zusätzliche, fehlende oder verlinkte Dateien → Abbruch
#   4. erst dann: setup/install.sh aus dem geprüften Archiv ausführen
# Ein unvollständig geladenes Skript tut nichts (alles steckt in main, das erst in der letzten Zeile startet).
#
# Debian 13 → 14 (später): `sudo bash install_kinas.sh --upgrade-debian` – wird freigeschaltet, sobald
# release.json unter "os_upgrade" einen Weg anbietet.
set -euo pipefail

REPO="reibbi/KiNAS"
API="https://api.github.com/repos/${REPO}"
# Nur für Tests der Entwicklung: andere API-Adresse (die KiNAS-Signatur wird trotzdem geprüft)
[[ -n "${KINAS_TEST_API:-}" ]] && API="$KINAS_TEST_API"
SIGNER='kinas-release namespaces="kinas-release" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKwI+A72s+NCCiJ5gZNobM46fvuE8Or5yglc1ntt94gs'
# Lese-Token (nur Inhalte lesen, nur dieses Repo) – nötig, solange das Repo privat ist
TOKEN="${KINAS_GITHUB_TOKEN:-}"

say() { printf '\e[1;35m==>\e[0m %s\n' "$*"; }
die() { printf '\e[1;31mFEHLER:\e[0m %s\n' "$*" >&2; exit 1; }

main() {
  [[ $EUID -eq 0 ]] || die "Bitte als root ausführen: sudo bash install_kinas.sh (oder vorher „su -“)."
  [[ -r /etc/os-release ]] || die "/etc/os-release fehlt"
  # shellcheck disable=SC1091
  . /etc/os-release
  [[ "${ID:-}" == "debian" ]] || die "KiNAS braucht Debian 13 (gefunden: ${PRETTY_NAME:-?})."
  local MAJOR="${VERSION_ID%%.*}"
  [[ "$TOKEN" =~ ^[A-Za-z0-9_]{20,255}$ ]] || TOKEN=""
  umask 022

  local MODE=install ADMIN_GIVEN=0 YES=0 FORCE=0
  ARGS=()
  for a in "$@"; do
    case "$a" in
      --upgrade-debian) MODE=upgrade ;;
      --yes|-y) YES=1 ;;
      --force) FORCE=1 ;;
      --admin) ADMIN_GIVEN=1; ARGS+=("$a") ;;
      *) ARGS+=("$a") ;;
    esac
  done

  say "KiNAS – ${PRETTY_NAME:-Debian} ($(uname -m))"
  export DEBIAN_FRONTEND=noninteractive
  local need=() c
  for c in curl:curl ssh-keygen:openssh-client python3:python3 sha256sum:coreutils tar:tar; do
    command -v "${c%%:*}" >/dev/null || need+=("${c#*:}")
  done
  dpkg -s ca-certificates >/dev/null 2>&1 || need+=(ca-certificates)
  if [[ ${#need[@]} -gt 0 ]]; then
    say "Installiere ${need[*]} aus den Debian-Paketquellen …"
    apt-get update -qq && apt-get install -y -qq "${need[@]}" >/dev/null || die "apt-get fehlgeschlagen – Internet/Paketquellen prüfen"
  fi

  # nur HTTPS, TLS ≥ 1.2, Weiterleitungen nur auf HTTPS
  CURL=(curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 3 --connect-timeout 20
        -H "User-Agent: KiNAS-install" -H "X-GitHub-Api-Version: 2022-11-28")
  [[ -n "${KINAS_TEST_API:-}" ]] && CURL=(curl -fsSL --retry 3 --connect-timeout 20 -H "User-Agent: KiNAS-install")
  local NOAUTH=("${CURL[@]}")
  [[ -n "$TOKEN" ]] && CURL+=(-H "Authorization: Bearer ${TOKEN}")

  REL=$("${CURL[@]}" -H "Accept: application/vnd.github.raw" "${API}/contents/release.json?ref=main") || {
    # Repo inzwischen öffentlich und Lese-Token gelöscht → ohne Token weiter
    [[ -n "$TOKEN" ]] && CURL=("${NOAUTH[@]}") && TOKEN="" &&
      REL=$("${CURL[@]}" -H "Accept: application/vnd.github.raw" "${API}/contents/release.json?ref=main")
  } || die "Konnte github.com/${REPO} nicht lesen (Internet? Repo privat und Zugang abgelaufen?)"

  if [[ $MODE == upgrade ]]; then
    local WAY; WAY=$(pick "os_upgrade.${MAJOR}")
    [[ -n "$WAY" ]] || die "Ein Wechsel von Debian ${MAJOR} auf die nächste Version wird von KiNAS noch nicht angeboten. Bis dahin Debian ${MAJOR} behalten."
    die "Debian-Wechsel: ${WAY} – dieser Ablauf folgt mit einer späteren KiNAS-Version."
  fi

  # debian2 = aktuelle Versionen, debian = Stand für ältere Updater (Fallback)
  local VER; VER=$(pick "debian2.${MAJOR}"); [[ -n "$VER" ]] || VER=$(pick "debian.${MAJOR}")
  [[ -n "$VER" ]] || die "Für Debian ${MAJOR} gibt es (noch) keine KiNAS-Version. Bitte Debian 13 verwenden."
  # dist = übersetzte Pakete je Plattform (Python-Version + Architektur) als Release-Anhang – ab 4.12.0
  local ASSET="" PLAT; PLAT=$(python3 -c 'import sys, platform; print(f"py{sys.version_info[0]}{sys.version_info[1]}-{platform.machine()}")')
  if [[ -n "$(pick "dist.${MAJOR}.version")" ]]; then
    VER=$(pick "dist.${MAJOR}.version")
    ASSET=$(pick "dist.${MAJOR}.assets.${PLAT}")
    [[ -n "$ASSET" ]] || die "KiNAS ${VER} gibt es nicht für diese Plattform (${PLAT}). Unterstützt: Debian ${MAJOR} auf $(python3 -c 'import json,sys; print(", ".join(json.loads(sys.stdin.read()).get("dist",{}).get(sys.argv[1],{}).get("assets",{})) or "–")' "$MAJOR" <<<"$REL")."
    [[ "$ASSET" =~ ^kinas-[A-Za-z0-9._-]+\.tar\.gz$ ]] || die "release.json: Paketname ungültig"
  fi
  [[ "$VER" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || die "release.json: Version ungültig"

  # Vorabversion: deutlich warnen
  if [[ "$(pick channel)" != stable ]]; then
    local CH; CH=$(pick channel); [[ "$CH" =~ ^rc([0-9]+)$ ]] && CH="Release Candidate ${BASH_REMATCH[1]}" || CH="Beta"
    printf '\n\e[1;33m  ⚠  ACHTUNG: KiNAS %s ist eine VORABVERSION (%s).\e[0m\n' "$VER" "$CH"
    printf '     Noch nicht ausreichend getestet – bis Version 5.0 NICHT für den produktiven Einsatz\n'
    printf '     und nicht für wichtige Daten. Nur zum Testen (z.B. in einer VM).\n'
  fi
  # Frisches Debian? KiNAS erzeugt smb.conf, exports, Firewall, nginx-Seite usw. selbst und ersetzt Vorhandenes.
  printf '\n\e[1m  WICHTIG: KiNAS ist für ein FRISCH installiertes Debian %s gedacht.\e[0m\n' "$MAJOR"
  printf '     KiNAS richtet Freigaben, Firewall, Webserver und Dienste selbst ein und ersetzt dabei vorhandene\n'
  printf '     Einstellungen. Auf einem bereits eingerichteten Server können Dienste ausfallen oder Daten unerreichbar werden.\n'
  fresh_check
  if [[ ${#HARD[@]} -gt 0 || ${#WARN[@]} -gt 0 ]]; then
    printf '\n     Gefunden:\n'
    local x
    for x in "${HARD[@]}"; do printf '     \e[1;31m✗ %s\e[0m\n' "$x"; done
    for x in "${WARN[@]}"; do printf '     \e[1;33m! %s\e[0m\n' "$x"; done
    if [[ ${#HARD[@]} -gt 0 && $FORCE == 0 ]]; then
      die "Dieses Debian ist nicht frisch und hat Konflikte mit KiNAS (✗). Bitte auf einem frischen Debian ${MAJOR} installieren – oder bewusst mit --force (auf eigenes Risiko)."
    fi
  else
    printf '     \e[1;32m✓ Keine Hinweise auf eine bestehende Einrichtung gefunden.\e[0m\n'
  fi
  # Haftungsausschluss (immer) – bestätigen lassen
  printf '\n\e[1m  HAFTUNGSAUSSCHLUSS\e[0m\n'
  printf '     KiNAS wird ohne jede Gewährleistung bereitgestellt. Es wird keine Garantie für Funktion,\n'
  printf '     Fehlerfreiheit, Datensicherheit oder Eignung für einen bestimmten Zweck übernommen.\n'
  printf '     Jede Nutzerin und jeder Nutzer ist für das eigene System und die eigenen Daten selbst\n'
  printf '     verantwortlich. Eine Haftung für Schäden, Datenverlust oder Fehler ist ausgeschlossen,\n'
  printf '     soweit gesetzlich zulässig (siehe LICENSE).\n\n'
  if [[ $YES == 0 ]]; then
    local ans=""
    if [[ -r /dev/tty ]] && { : </dev/tty; } 2>/dev/null; then
      read -r -p "     Akzeptierst du das und willst installieren? (ja/nein) " ans </dev/tty || true
    else
      die "Kein Terminal für die Rückfrage – mit --yes bestätigen, dass du Haftungsausschluss und Hinweise gelesen hast und akzeptierst."
    fi
    [[ "${ans,,}" =~ ^(ja|j|yes|y)$ ]] || die "Abgebrochen – nichts installiert."
  fi

  # Admin der Weboberfläche: per sudo → aufrufender Benutzer; als root ohne --admin → nachfragen
  if [[ $ADMIN_GIVEN == 0 && ( -z "${SUDO_USER:-}" || "${SUDO_USER}" == root ) ]]; then
    local first; first=$(getent passwd | awk -F: '$3>=1000 && $3<60000 && $7 !~ /(nologin|false)$/ {print $1; exit}')
    local who="$first"
    if [[ -r /dev/tty ]] && { : </dev/tty; } 2>/dev/null; then
      read -r -p "Welcher Linux-Benutzer soll Admin der Weboberfläche werden? [${first:-keiner}] " who </dev/tty || true
      who="${who:-$first}"
    fi
    [[ -n "$who" ]] || die "Kein Admin-Benutzer: erst einen Benutzer anlegen (adduser NAME) oder --admin NAME angeben."
    getent passwd "$who" >/dev/null || die "Benutzer „${who}“ gibt es nicht (adduser ${who})."
    ARGS+=(--admin "$who")
    say "Admin der Weboberfläche: ${who}"
  fi

  say "Lade KiNAS ${VER} …"
  WORK=$(mktemp -d /var/tmp/kinas-setup.XXXXXX)
  trap 'rm -rf "$WORK"' EXIT
  if [[ -n "$ASSET" ]]; then
    local AURL
    AURL=$("${CURL[@]}" -H "Accept: application/vnd.github+json" "${API}/releases/tags/v${VER}" | python3 -c 'import json,sys
d = json.load(sys.stdin); print(next((a["url"] for a in d.get("assets", []) if a.get("name") == sys.argv[1]), ""))' "$ASSET") \
      || die "Release v${VER} nicht lesbar"
    [[ -n "$AURL" ]] || die "Paket ${ASSET} fehlt im Release v${VER}"
    "${CURL[@]}" -H "Accept: application/octet-stream" -o "$WORK/kinas.tar.gz" "$AURL" || die "Download fehlgeschlagen"
  else
    "${CURL[@]}" -o "$WORK/kinas.tar.gz" "${API}/tarball/refs/tags/v${VER}" || die "Download fehlgeschlagen"
  fi
  mkdir "$WORK/src"
  tar -xzf "$WORK/kinas.tar.gz" -C "$WORK/src" --no-same-owner --no-same-permissions || die "Archiv beschädigt"
  [[ $(find "$WORK/src" -mindepth 1 -maxdepth 1 | wc -l) -eq 1 ]] || die "Archiv hat unerwarteten Aufbau"
  local SRC; SRC=$(find "$WORK/src" -mindepth 1 -maxdepth 1 -type d)
  local SETUP=setup/install.sh
  [[ -f "$SRC/$SETUP" ]] || SETUP=install.sh          # Versionen vor 2.9.0
  [[ -f "$SRC/$SETUP" && -f "$SRC/MANIFEST.sha256" && -f "$SRC/MANIFEST.sha256.sig" ]] || die "Archiv unvollständig"

  say "Prüfe KiNAS-Signatur …"
  printf '%s\n' "$SIGNER" > "$WORK/signers"
  ssh-keygen -Y verify -f "$WORK/signers" -I kinas-release -n kinas-release -s "$SRC/MANIFEST.sha256.sig" \
    < "$SRC/MANIFEST.sha256" >/dev/null 2>&1 || die "Signatur ungültig – Archiv wird NICHT installiert"
  ( cd "$SRC"
    [[ -z "$(find . -type l -print -quit)" ]] || die "Archiv enthält symbolische Links"
    [[ -z "$(find . ! -type f ! -type d -print -quit)" ]] || die "Archiv enthält Sonderdateien"
    sha256sum --quiet --strict -c MANIFEST.sha256 >/dev/null 2>&1 || die "Prüfsummen stimmen nicht – Archiv wird NICHT installiert"
    diff <(find . -type f ! -name MANIFEST.sha256 ! -name MANIFEST.sha256.sig | sed 's|^\./||' | LC_ALL=C sort) \
         <(sed 's/^[0-9a-f]\{64\}  //' MANIFEST.sha256 | LC_ALL=C sort) >/dev/null \
      || die "Archiv enthält zusätzliche oder fehlende Dateien" )
  say "Signatur und $(wc -l < "$SRC/MANIFEST.sha256") Prüfsummen in Ordnung"

  install -d -m 0700 /etc/kinas
  echo "github:${REPO}" > /etc/kinas/origin

  say "Starte Installation (dauert einige Minuten) …"
  cd "$SRC"
  bash "./$SETUP" "${ARGS[@]}" </dev/null
  local ip; ip=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')
  say "Fertig. Weboberfläche: https://${ip:-$(hostname -f)}/ (Anmeldung mit dem Linux-Passwort des Admin-Benutzers)"
}

fresh_check() {   # füllt HARD (Abbruch ohne --force) und WARN (Hinweis) – nur lesend
  HARD=(); WARN=()
  if [[ -d /opt/kinas/backend/kinas ]]; then return; fi          # KiNAS schon da → erneute Installation/Update, kein Konflikt
  local p
  for p in openmediavault casaos yunohost proxmox-ve truenas webmin ispconfig froxlor; do
    dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed" && HARD+=("Andere Server-Verwaltung installiert: $p")
  done
  local web; web=$(ss -Hltnp '( sport = :80 or sport = :443 )' 2>/dev/null | grep -o 'users:(("[^"]*"' | cut -d'"' -f2 | sort -u | tr '\n' ' ')
  for p in $web; do
    [[ $p == nginx ]] && continue
    HARD+=("Ein anderer Webserver belegt Port 80/443: $p (KiNAS braucht diese Ports)")
  done
  if [[ -d /etc/nginx/sites-enabled ]] && ls /etc/nginx/sites-enabled 2>/dev/null | grep -qv '^default$'; then
    WARN+=("nginx hat bereits eigene Seiten (/etc/nginx/sites-enabled) – KiNAS legt seine eigene dazu und belegt Port 443")
  fi
  if [[ -f /etc/samba/smb.conf ]] && grep -E '^\s*\[' /etc/samba/smb.conf | grep -viqE '^\s*\[(global|homes|printers|print\$)\]'; then
    HARD+=("Samba hat bereits Freigaben in /etc/samba/smb.conf – KiNAS würde diese Datei ersetzen")
  fi
  if [[ -f /etc/exports ]] && grep -qvE '^\s*(#|$)' /etc/exports; then
    HARD+=("NFS-Freigaben in /etc/exports vorhanden – KiNAS würde diese Datei ersetzen")
  fi
  for p in ufw firewalld; do
    systemctl is-active -q "$p" 2>/dev/null && HARD+=("Firewall $p ist aktiv – verträgt sich nicht mit der KiNAS-Firewall (nftables)")
  done
  if command -v docker >/dev/null && [[ -n "$(docker ps -aq 2>/dev/null)" ]]; then
    WARN+=("Docker-Container vorhanden ($(docker ps -aq | wc -l)) – sie bleiben, erscheinen aber in KiNAS; eigene Firewall-Regeln prüfen")
  fi
  if command -v virsh >/dev/null && [[ -n "$(virsh -q list --all --name 2>/dev/null)" ]]; then
    WARN+=("Virtuelle Maschinen vorhanden – sie bleiben, erscheinen aber in KiNAS")
  fi
  if [[ -s /etc/mdadm/mdadm.conf ]] && grep -q '^ARRAY' /etc/mdadm/mdadm.conf; then
    WARN+=("RAID-Verbünde vorhanden – KiNAS übernimmt sie, vorher Sicherung anlegen")
  fi
}

pick() {   # Wert aus release.json, Schlüssel mit Punkten
  python3 -c 'import json,sys
d=json.load(sys.stdin); v=d
for x in sys.argv[1].split("."): v=v.get(x) if isinstance(v, dict) else None
print(v if isinstance(v, str) else "")' "$1" <<<"$REL"
}

main "$@"
