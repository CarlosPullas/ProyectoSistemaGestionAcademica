#!/bin/bash

set -u

ORACLE_HOME=/u01/app/oracle/product/19.0.0/dbhome_1
ORACLE_SID=orclcdb
ENV_FILE=/root/.env

export ORACLE_HOME
export ORACLE_SID
export LD_LIBRARY_PATH=$ORACLE_HOME/lib
export PATH=$ORACLE_HOME/bin:$PATH

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: ejecuta este script como root."
    echo "Ejemplo:"
    echo "  su -"
    echo "  /root/demo_limpiar_bases.sh"
    exit 1
fi

if [ ! -f "$ENV_FILE" ]; then
    echo "ERROR: no existe $ENV_FILE"
    exit 1
fi

if [ "${1-}" != "--confirmar" ]; then
    echo "Este script BORRA los datos academicos de demo en:"
    echo "- MariaDB: estudiantes, docentes, asignaturas"
    echo "- Oracle: matriculas, calificaciones"
    echo "- SQL Server: reporte_academico"
    echo ""
    echo "Para confirmar ejecuta:"
    echo "  /root/demo_limpiar_bases.sh --confirmar"
    exit 1
fi

set -a
. "$ENV_FILE"
set +a

mysql_cmd() {
    if [ -n "${MARIADB_PASSWORD-}" ]; then
        mysql -h "$MARIADB_HOST" -u "$MARIADB_USER" --password="$MARIADB_PASSWORD" "$@"
    else
        mysql -h "$MARIADB_HOST" -u "$MARIADB_USER" "$@"
    fi
}

echo "Limpiando MariaDB..."
mysql_cmd <<SQL
USE $MARIADB_DATABASE;
SET FOREIGN_KEY_CHECKS=0;
TRUNCATE TABLE estudiantes;
TRUNCATE TABLE docentes;
TRUNCATE TABLE asignaturas;
SET FOREIGN_KEY_CHECKS=1;
SQL

echo "Limpiando Oracle..."
su - oracle -c "export ORACLE_HOME=$ORACLE_HOME; export PATH=$ORACLE_HOME/bin:\$PATH; sqlplus -s $ORACLE_USER/$ORACLE_PASSWORD@$ORACLE_DSN <<SQL
TRUNCATE TABLE calificaciones;
TRUNCATE TABLE matriculas;
EXIT;
SQL"

echo "Limpiando SQL Server..."
/opt/mssql-tools18/bin/sqlcmd -S "$SQLSERVER_HOST" -U "$SQLSERVER_USER" -P "$SQLSERVER_PASSWORD" -C -Q "
USE $SQLSERVER_DATABASE;
DELETE FROM reporte_academico;
"

echo ""
echo "Bases academicas limpias para demo."
echo "Siguiente paso recomendado:"
echo "  /root/demo_insertar_caso_manual.sh"

