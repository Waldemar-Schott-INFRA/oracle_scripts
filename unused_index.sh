#!/bin/bash
export LC_ALL=C.UTF-8
export NLS_LANG="${NLS_LANG%%.*}.AL32UTF8"
SCRIPTPATH=/tmp/notusedindex
if ! [ -d $SCRIPTPATH ];then mkdir $SCRIPTPATH; fi
SQL_FILE="$SCRIPTPATH/unused_index.sql"
SID=$(df -h | grep /oracle/[A-Z0-9]*$|awk -F "/" '{print $NF}')
SIDLOWER=$(echo $SID|awk '{print tolower($0)}')
LOG_FILE="$SCRIPTPATH/notused_$SID.log"
HTML_FILE="$SCRIPTPATH/notused_$SID.html"
DATUM=$(date +"%Y%m%d__%H_%M_%S")
TAGE=365
VERTEILER="Waldemar.schott@burda.com"
#VERTEILER="Waldemar.schott@burda.com philippe.brechenmacher@burda.com frank.ockenfuss@burda.com Dennis.Gampe@burda.com Klaus.Gindner@burda.com  manfred.delakowitz@burda.com"
MAIL=/usr/bin/s-nail

echo "SET echo off
SET pagesize 50000
SET linesize 180
SET trimspool on
SET tab off
column index_name format a30
column table_name format a30
column created_at format a19
column last_used format a19
column last_flush_time format a19
column days_unused format 99999
column total_access_count format 999999999999
column size_gb format 99990.99
column constraint_index format a10
column collection_type format a15
BREAK ON REPORT
COMPUTE SUM LABEL 'TOTAL GB' OF size_gb ON REPORT
spool $LOG_FILE
prompt Index usage collection status:
SELECT index_stats_enabled,
    DECODE(index_stats_collection_type, 0, 'ALL', 1, 'SAMPLED', 'UNKNOWN') AS collection_type,
    TO_CHAR(last_flush_time, 'YYYY-MM-DD HH24:MI:SS') AS last_flush_time
FROM   v\$index_usage_info;

prompt Index candidates: last recorded use older than $TAGE days.
prompt Indexes without any usage data (never seen by index usage tracking) are excluded.
SELECT indexes.index_name,
    indexes.table_name,
    TO_CHAR(objects.created, 'YYYY-MM-DD HH24:MI:SS') AS created_at,
    TO_CHAR(usage.last_used, 'YYYY-MM-DD HH24:MI:SS') AS last_used,
    TRUNC(SYSDATE - usage.last_used) AS days_unused,
    usage.total_access_count,
    ROUND(NVL(segments.bytes, 0) / 1024 / 1024 / 1024, 2) AS size_gb,
    CASE WHEN EXISTS (
        SELECT 1
        FROM   dba_constraints constraints
        WHERE  constraints.index_owner = indexes.owner
        AND    constraints.index_name = indexes.index_name
        AND    constraints.constraint_type IN ('P', 'U')
    ) THEN 'YES' ELSE 'NO' END AS constraint_index
FROM   dba_indexes indexes
JOIN dba_objects objects
    ON objects.owner = indexes.owner
      AND objects.object_name = indexes.index_name
      AND objects.object_type = 'INDEX'
JOIN dba_index_usage usage
    ON usage.object_id = objects.object_id
LEFT JOIN (
    SELECT owner, segment_name, SUM(bytes) AS bytes
    FROM   dba_segments
    WHERE  segment_type LIKE 'INDEX%'
    GROUP BY owner, segment_name
) segments
    ON segments.owner = indexes.owner
      AND segments.segment_name = indexes.index_name
WHERE  indexes.owner = 'SYSADM'
AND    usage.last_used < SYSDATE - $TAGE
ORDER BY usage.last_used, indexes.index_name;
spool off;
exit;
" > $SQL_FILE

sqlplus -s '/ as sysdba' @"$SQL_FILE"
echo "Auswertung von SAP System $SID am $DATUM" >> "$LOG_FILE"

# HTML mit fester Schriftbreite, damit die Spalten im Mail-Client ausgerichtet bleiben
{
  echo "<html><body>"
  echo "<pre style=\"font-family: Consolas, 'Courier New', monospace; font-size: 11px; white-space: pre;\">"
  sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' "$LOG_FILE"
  echo "</pre></body></html>"
} > "$HTML_FILE"

$MAIL -M text/html -S sendcharsets=utf-8 -s "unused Index Analyse von ${SID}" -a "$LOG_FILE" $VERTEILER < "$HTML_FILE"
