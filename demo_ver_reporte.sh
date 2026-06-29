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
    echo "  /root/demo_insertar_caso_manual.sh"
    exit 1
fi

if [ ! -f "$ENV_FILE" ]; then
    echo "ERROR: no existe $ENV_FILE"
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

echo "Insertando datos maestros en MariaDB..."
mysql_cmd <<SQL
USE $MARIADB_DATABASE;

INSERT INTO estudiantes
(id_estudiante, cedula, nombres, apellidos, correo, carrera, estado)
VALUES
(9001, '9999999999', 'Carlos', 'Demo', 'carlos.demo@udla.edu.ec', 'Software', 'ACTIVO');

INSERT INTO docentes
(id_docente, nombres, apellidos, especialidad, estado)
VALUES
(901, 'Ana', 'Profesora', 'Base de Datos', 'ACTIVO');

INSERT INTO asignaturas
(id_asignatura, nombre, creditos, carrera, estado)
VALUES
(801, 'Integracion de Bases de Datos', 4, 'Software', 'ACTIVO');

SELECT id_estudiante, nombres, apellidos, carrera FROM estudiantes;
SELECT id_docente, nombres, apellidos, especialidad FROM docentes;
SELECT id_asignatura, nombre, creditos, carrera FROM asignaturas;
SQL

echo ""
echo "Insertando datos transaccionales en Oracle..."
su - oracle -c "export ORACLE_HOME=$ORACLE_HOME; export PATH=$ORACLE_HOME/bin:\$PATH; sqlplus -s $ORACLE_USER/$ORACLE_PASSWORD@$ORACLE_DSN <<SQL
INSERT INTO matriculas
VALUES
(90001, 9001, 801, 901, '2026-2', 'ACTIVA');

INSERT INTO calificaciones
VALUES
(900001, 90001, 9.50, 8.70, 9.10, 'APROBADO');

COMMIT;

SELECT id_matricula, id_estudiante, id_asignatura, id_docente, periodo, estado
FROM matriculas;

SELECT id_calificacion, id_matricula, nota1, nota2, nota_final, estado
FROM calificaciones;
EXIT;
SQL"

echo ""
echo "Caso manual insertado."
echo "Siguiente paso:"
echo "  /root/run_etl.sh"
echo ""
echo "Luego valida con:"
echo "  /root/demo_ver_reporte.sh"

