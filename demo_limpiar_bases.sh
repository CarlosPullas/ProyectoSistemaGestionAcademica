#!/bin/bash

set -u

ORACLE_HOME=/u01/app/oracle/product/19.0.0/dbhome_1
ORACLE_SID=orclcdb
ENV_FILE=/root/.env

export ORACLE_HOME
export ORACLE_SID
export LD_LIBRARY_PATH=$ORACLE_HOME/lib
export PATH=$ORACLE_HOME/bin:$PATH

FULL_MODE=0
ETL_MODE=0

for arg in "$@"; do
    case "$arg" in
        --full)
            FULL_MODE=1
            ;;
        --etl)
            ETL_MODE=1
            ;;
        --help|-h)
            echo "Uso:"
            echo "  /root/preparar_presentacion.sh          # levanta servicios y valida sin borrar datos"
            echo "  /root/preparar_presentacion.sh --etl    # valida y reconstruye reporte_academico"
            echo "  /root/preparar_presentacion.sh --full   # borra/regenera datos masivos y ejecuta ETL"
            exit 0
            ;;
        *)
            echo "Opcion no reconocida: $arg"
            exit 1
            ;;
    esac
done

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: ejecuta este script como root."
    echo "Ejemplo: su -"
    echo "         /root/preparar_presentacion.sh"
    exit 1
fi

if [ ! -f "$ENV_FILE" ]; then
    echo "ERROR: no existe $ENV_FILE"
    echo "Crea el archivo con las variables reales antes de ejecutar."
    exit 1
fi

set -a
. "$ENV_FILE"
set +a

FAILED=0

step() {
    echo ""
    echo "============================================================"
    echo "$1"
    echo "============================================================"
}

ok() {
    echo "[OK] $1"
}

fail() {
    echo "[ERROR] $1"
    FAILED=1
}

run_check() {
    local description="$1"
    shift

    if "$@"; then
        ok "$description"
    else
        fail "$description"
    fi
}

required_var() {
    local name="$1"
    local value="${!name-}"

    if [ -z "$value" ]; then
        fail "Falta variable $name en $ENV_FILE"
        return 1
    fi

    ok "Variable $name cargada"
}

mysql_cmd() {
    if [ -n "${MARIADB_PASSWORD-}" ]; then
        mysql -h "$MARIADB_HOST" -u "$MARIADB_USER" --password="$MARIADB_PASSWORD" "$@"
    else
        mysql -h "$MARIADB_HOST" -u "$MARIADB_USER" "$@"
    fi
}

start_service() {
    local service="$1"

    if systemctl is-active --quiet "$service"; then
        ok "$service ya esta activo"
    else
        echo "Iniciando $service..."
        if systemctl start "$service"; then
            ok "$service iniciado"
        else
            fail "No se pudo iniciar $service"
        fi
    fi
}

step "1. Validando archivo .env"
required_var MARIADB_HOST
required_var MARIADB_USER
required_var MARIADB_DATABASE
required_var ORACLE_USER
required_var ORACLE_PASSWORD
required_var ORACLE_DSN
required_var SQLSERVER_HOST
required_var SQLSERVER_DATABASE
required_var SQLSERVER_USER
required_var SQLSERVER_PASSWORD

step "2. Validando comandos necesarios"
run_check "mysql disponible" command -v mysql
run_check "sqlplus disponible" command -v sqlplus
run_check "sqlcmd disponible" test -x /opt/mssql-tools18/bin/sqlcmd
run_check "python3 disponible" command -v python3

step "3. Validando dependencias Python"
python3 - <<'PY'
import importlib
modules = ["dotenv", "pymysql", "cx_Oracle", "pyodbc", "faker"]
missing = []

for module in modules:
    try:
        importlib.import_module(module)
    except Exception:
        missing.append(module)

if missing:
    print("Faltan modulos:", ", ".join(missing))
    raise SystemExit(1)

print("Dependencias Python OK")
PY
if [ $? -eq 0 ]; then
    ok "Dependencias Python instaladas"
else
    fail "Faltan dependencias Python"
fi

step "4. Iniciando servicios MariaDB y SQL Server"
start_service mariadb
start_service mssql-server

step "5. Iniciando Listener Oracle"
su - oracle -c "export ORACLE_HOME=$ORACLE_HOME; export PATH=$ORACLE_HOME/bin:\$PATH; lsnrctl status" >/tmp/presentacion_listener_status.txt 2>&1
if grep -q "STATUS of the LISTENER" /tmp/presentacion_listener_status.txt; then
    ok "Listener Oracle ya esta activo"
else
    echo "Iniciando listener Oracle..."
    if su - oracle -c "export ORACLE_HOME=$ORACLE_HOME; export PATH=$ORACLE_HOME/bin:\$PATH; lsnrctl start"; then
        ok "Listener Oracle iniciado"
    else
        fail "No se pudo iniciar el listener Oracle"
    fi
fi

step "6. Abriendo Oracle CDB/PDB"
su - oracle -c "export ORACLE_HOME=$ORACLE_HOME; export ORACLE_SID=$ORACLE_SID; export PATH=$ORACLE_HOME/bin:\$PATH; sqlplus -s / as sysdba <<EOF
SET PAGESIZE 100
SELECT status FROM v\\\$instance;
EXIT;
EOF" >/tmp/presentacion_oracle_status.txt 2>&1

if grep -q "OPEN" /tmp/presentacion_oracle_status.txt; then
    ok "Oracle CDB ya esta abierto"
else
    echo "Iniciando Oracle CDB..."
    su - oracle -c "export ORACLE_HOME=$ORACLE_HOME; export ORACLE_SID=$ORACLE_SID; export PATH=$ORACLE_HOME/bin:\$PATH; sqlplus -s / as sysdba <<EOF
STARTUP;
EXIT;
EOF" || fail "No se pudo iniciar Oracle CDB"
fi

su - oracle -c "export ORACLE_HOME=$ORACLE_HOME; export ORACLE_SID=$ORACLE_SID; export PATH=$ORACLE_HOME/bin:\$PATH; sqlplus -s / as sysdba <<EOF
SET PAGESIZE 100
ALTER SESSION SET CONTAINER=ORCLPDB;
SELECT open_mode FROM v\\\$pdbs WHERE name = 'ORCLPDB';
EXIT;
EOF" >/tmp/presentacion_pdb_status.txt 2>&1

if grep -q "READ WRITE" /tmp/presentacion_pdb_status.txt; then
    ok "ORCLPDB ya esta abierta en READ WRITE"
else
    echo "Abriendo ORCLPDB..."
    su - oracle -c "export ORACLE_HOME=$ORACLE_HOME; export ORACLE_SID=$ORACLE_SID; export PATH=$ORACLE_HOME/bin:\$PATH; sqlplus -s / as sysdba <<EOF
ALTER PLUGGABLE DATABASE ORCLPDB OPEN;
EXIT;
EOF" || fail "No se pudo abrir ORCLPDB"
fi

su - oracle -c "export ORACLE_HOME=$ORACLE_HOME; export ORACLE_SID=$ORACLE_SID; export PATH=$ORACLE_HOME/bin:\$PATH; sqlplus -s / as sysdba <<EOF
SET PAGESIZE 100
ALTER SYSTEM REGISTER;
SELECT status FROM v\\\$instance;
SHOW PDBS;
EXIT;
EOF" | tee /tmp/presentacion_oracle_open.txt

if grep -q "OPEN" /tmp/presentacion_oracle_open.txt && grep -q "ORCLPDB" /tmp/presentacion_oracle_open.txt; then
    ok "Oracle esta abierto y ORCLPDB esta disponible"
else
    fail "Oracle no quedo abierto correctamente"
fi

step "7. Validando listener y servicio ORCLPDB"
su - oracle -c "export ORACLE_HOME=$ORACLE_HOME; export PATH=$ORACLE_HOME/bin:\$PATH; lsnrctl status" | tee /tmp/presentacion_listener_ready.txt
if grep -qi "orclpdb" /tmp/presentacion_listener_ready.txt && grep -q "READY" /tmp/presentacion_listener_ready.txt; then
    ok "Servicio ORCLPDB registrado en listener"
else
    fail "Servicio ORCLPDB no aparece READY en listener"
fi

if [ "$FULL_MODE" -eq 1 ]; then
    step "8. Modo FULL: regenerando datos masivos con Faker"
    if /root/run_faker_limpio.sh; then
        ok "Faker masivo ejecutado correctamente"
    else
        fail "Fallo la carga masiva con Faker"
    fi

    step "9. Modo FULL: ejecutando ETL"
    if /root/run_etl.sh; then
        ok "ETL ejecutado correctamente"
    else
        fail "Fallo el ETL"
    fi
elif [ "$ETL_MODE" -eq 1 ]; then
    step "8. Modo ETL: reconstruyendo reporte_academico"
    if /root/run_etl.sh; then
        ok "ETL ejecutado correctamente"
    else
        fail "Fallo el ETL"
    fi
else
    step "8. Modo validacion: no se modifican datos"
    ok "No se ejecuto Faker ni ETL. Usa --etl o --full si necesitas recargar."
fi

step "9. Conteos MariaDB"
mysql_cmd -e "
USE $MARIADB_DATABASE;
SELECT COUNT(*) AS total_estudiantes FROM estudiantes;
SELECT COUNT(*) AS total_docentes FROM docentes;
SELECT COUNT(*) AS total_asignaturas FROM asignaturas;
" || fail "No se pudieron consultar conteos de MariaDB"

step "10. Conteos Oracle"
su - oracle -c "export ORACLE_HOME=$ORACLE_HOME; export PATH=$ORACLE_HOME/bin:\$PATH; sqlplus -s $ORACLE_USER/$ORACLE_PASSWORD@$ORACLE_DSN <<EOF
SELECT COUNT(*) AS total_matriculas FROM matriculas;
SELECT COUNT(*) AS total_calificaciones FROM calificaciones;
EXIT;
EOF" || fail "No se pudieron consultar conteos de Oracle"

step "11. Conteos SQL Server"
/opt/mssql-tools18/bin/sqlcmd -S "$SQLSERVER_HOST" -U "$SQLSERVER_USER" -P "$SQLSERVER_PASSWORD" -C -Q "
USE $SQLSERVER_DATABASE;
SELECT COUNT(*) AS total_reportes FROM reporte_academico;
SELECT TOP 5 periodo, id_estudiante, estudiante, asignatura, docente, nota_final, estado
FROM reporte_academico
ORDER BY id_reporte DESC;
" || fail "No se pudieron consultar conteos de SQL Server"

step "12. Resumen final"
if [ "$FAILED" -eq 0 ]; then
    echo "TODO OK PARA LA PRESENTACION."
    echo ""
    echo "Servicios listos:"
    echo "- MariaDB"
    echo "- Oracle Listener"
    echo "- Oracle CDB/PDB ORCLPDB"
    echo "- SQL Server"
    echo ""
    echo "Scripts principales:"
    echo "- /root/run_faker_limpio.sh"
    echo "- /root/run_etl.sh"
    echo "- /root/preparar_presentacion.sh"
    exit 0
fi

echo "HAY ERRORES. Revisa los mensajes [ERROR] anteriores."
exit 1
