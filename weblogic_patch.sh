#!/bin/bash
set -Eeuo pipefail

# Cron startet mit minimalem PATH (ohne /usr/sbin, /sbin); runuser/systemctl liegen dort.
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin${PATH:+:${PATH}}"

SCRIPT_NAME="$(basename "$0")"

PATCH_SOURCE_DIR="/sapshare/scripts/oracle_weblogic/patches/AKTUELL"
PATCH_TARGET_DIR="/peoplesys/pshome/Weblogic_Patch"
PS_USER="psadm1"

ORACLE_HOME="/peoplesys/pshome/PT86017/pt/bea"
JAVA_BIN="/peoplesys/pshome/PT86017/pt/jdk/bin/java"
OPATCH_BIN="${ORACLE_HOME}/OPatch/opatch"
WEB_SERVICE="pswebserv.service"

LOG_DIR="/scripts/logs"
LOG_TS="$(date '+%Y%m%d_%H%M')"
LOG_FILE="${LOG_DIR}/weblogic_patch_${LOG_TS}.log"

SERVICE_STOPPED=0

mkdir -p "${LOG_DIR}"
touch "${LOG_FILE}"
chmod 640 "${LOG_FILE}"

exec > >(tee -a "${LOG_FILE}") 2>&1

log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"
}

fail() {
  log "FEHLER: $*"
  exit 1
}

cleanup_on_error() {
  local rc=$?
  if [[ $SERVICE_STOPPED -eq 1 ]]; then
    log "Fehlerfall erkannt. Versuche ${WEB_SERVICE} wieder zu starten..."
    systemctl start "${WEB_SERVICE}" || true
  fi
  log "Script wurde mit Rückgabewert ${rc} beendet."
  exit "$rc"
}
trap cleanup_on_error ERR

run_as_psadm1() {
  runuser -u "${PS_USER}" -- "$@"
}

run_as_psadm1_shell() {
  runuser -u "${PS_USER}" -- bash -c "$*"
}

require_file() {
  local f="$1"
  [[ -f "$f" ]] || fail "Datei nicht gefunden: $f"
}

require_dir() {
  local d="$1"
  [[ -d "$d" ]] || fail "Verzeichnis nicht gefunden: $d"
}

require_cmd() {
  local c="$1"
  command -v "$c" >/dev/null 2>&1 || fail "Befehl nicht gefunden: $c"
}

log "Starte ${SCRIPT_NAME}"
log "Logdatei: ${LOG_FILE}"

if [[ $(id -u) -ne 0 ]]; then
  fail "Dieses Script muss als root ausgeführt werden."
fi

require_cmd runuser
require_cmd unzip
require_cmd systemctl
require_cmd grep
require_cmd find
require_cmd chown
require_cmd basename
require_cmd tee
require_cmd mkdir
require_cmd touch

require_dir "${PATCH_SOURCE_DIR}"
require_dir "${PATCH_TARGET_DIR}"
require_file "${JAVA_BIN}"
require_file "${OPATCH_BIN}"

id "${PS_USER}" >/dev/null 2>&1 || fail "User ${PS_USER} existiert nicht."
PS_GROUP="$(id -gn "${PS_USER}")"

# ZIP-Dateien ermitteln
shopt -s nullglob
opatch_zip_candidates=( "${PATCH_SOURCE_DIR}"/p28186730*_Generic.zip )
patch_zip_candidates=( "${PATCH_SOURCE_DIR}"/p*_Generic.zip )
shopt -u nullglob

[[ ${#opatch_zip_candidates[@]} -eq 1 ]] || fail "Es muss genau ein OPatch-ZIP p28186730*_Generic.zip vorhanden sein."
OPATCH_ZIP="${opatch_zip_candidates[0]}"

PATCH_ZIP=""
for f in "${patch_zip_candidates[@]}"; do
  base="$(basename "$f")"
  if [[ ! "$base" =~ ^p28186730_.*_Generic\.zip$ ]]; then
    if [[ -n "${PATCH_ZIP}" ]]; then
      fail "Es wurde mehr als ein WebLogic-Patch-ZIP gefunden. Bitte Verzeichnis bereinigen."
    fi
    PATCH_ZIP="$f"
  fi
done

[[ -n "${PATCH_ZIP}" ]] || fail "Kein WebLogic-Patch-ZIP gefunden."

PATCH_BASENAME="$(basename "${PATCH_ZIP}")"
if [[ "${PATCH_BASENAME}" =~ ^p([0-9]+)_.*_Generic\.zip$ ]]; then
  PATCH_ID="${BASH_REMATCH[1]}"
else
  fail "Patch-ID konnte nicht aus Dateinamen ermittelt werden: ${PATCH_BASENAME}"
fi

OPATCH_PATCH_DIR="${PATCH_TARGET_DIR}/6880880"
WL_PATCH_DIR="${PATCH_TARGET_DIR}/${PATCH_ID}"

log "OPatch-ZIP: ${OPATCH_ZIP}"
log "WebLogic-Patch-ZIP: ${PATCH_ZIP}"
log "Ermittelte Patch-ID: ${PATCH_ID}"

# Vorab prüfen, ob Patch bereits installiert ist
log "Prüfe vorab, ob Patch ${PATCH_ID} bereits installiert ist"
if run_as_psadm1_shell "'${OPATCH_BIN}' lsinventory | grep -Eq '(^|[^0-9])${PATCH_ID}([^0-9]|$)'"; then
  log "Patch ${PATCH_ID} ist bereits installiert. Es wird nichts unternommen."
  exit 0
fi

# Zielverzeichnis leeren
log "Lösche kompletten Inhalt unter ${PATCH_TARGET_DIR}"
find "${PATCH_TARGET_DIR}" -mindepth 1 -maxdepth 1 -exec rm -rf {} +

# Eigentümer sicherstellen
chown -R "${PS_USER}:${PS_GROUP}" "${PATCH_TARGET_DIR}"

# ZIP-Dateien als psadm1 entpacken
log "Entpacke OPatch-ZIP nach ${PATCH_TARGET_DIR}"
run_as_psadm1 unzip -oq "${OPATCH_ZIP}" -d "${PATCH_TARGET_DIR}"

log "Entpacke WebLogic-Patch-ZIP nach ${PATCH_TARGET_DIR}"
run_as_psadm1 unzip -oq "${PATCH_ZIP}" -d "${PATCH_TARGET_DIR}"

# Eigentümer nach dem Entpacken nochmals sicherstellen
chown -R "${PS_USER}:${PS_GROUP}" "${PATCH_TARGET_DIR}"

require_dir "${OPATCH_PATCH_DIR}"
require_dir "${WL_PATCH_DIR}"
require_file "${OPATCH_PATCH_DIR}/opatch_generic.jar"

log "Check OPatch Version vor dem Patchen"
run_as_psadm1 "${OPATCH_BIN}" version

log "Installiere OPatch Update"
run_as_psadm1 "${JAVA_BIN}" -jar "${OPATCH_PATCH_DIR}/opatch_generic.jar" -silent "oracle_home=${ORACLE_HOME}"

log "Check OPatch Version nach dem Patchen"
run_as_psadm1 "${OPATCH_BIN}" version

log "Stoppe Webserver ${WEB_SERVICE}"
systemctl stop "${WEB_SERVICE}"
SERVICE_STOPPED=1

log "Installiere WebLogic Patch ${PATCH_ID}"
run_as_psadm1_shell "cd '${WL_PATCH_DIR}' && '${OPATCH_BIN}' apply -silent"

log "Starte Webserver ${WEB_SERVICE}"
systemctl start "${WEB_SERVICE}"
SERVICE_STOPPED=0

log "Prüfe, ob Patch ${PATCH_ID} installiert ist"
run_as_psadm1_shell "'${OPATCH_BIN}' lsinventory | grep -E '(^|[^0-9])${PATCH_ID}([^0-9]|$)'"

log "Patchvorgang erfolgreich abgeschlossen."
log "Script wurde erfolgreich beendet."
