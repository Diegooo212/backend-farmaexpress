#!/usr/bin/env bash
# Pasa el MySQL de la EC2 de base de datos (instalar-mysql.sh, systemd) a Docker Compose, con todos sus datos.
# Se ejecuta UNA vez, conectado a esa EC2, desde la carpeta del repo clonado:
#   sudo bash deploy/ec2/migrar-mysql-docker.sh
# Pide las dos contraseñas actuales (o tómalas de DB_ROOT_PASSWORD y DB_APP_PASSWORD).
#
# 1. Respalda todas las bases farmaexpress_* en /var/backups.
# 2. Detiene el MySQL de systemd, levanta el contenedor y restaura el respaldo.
# 3. Compara fila por fila cuántos registros tiene cada tabla. Si algo no calza, vuelve al MySQL anterior.
# El MySQL anterior no se borra: queda detenido, con sus datos en /var/lib/mysql.
set -euo pipefail

[ "$(id -u)" = 0 ] || { echo "Ejecútalo con sudo."; exit 1; }
cd "$(dirname "$0")/../.."
APP_USER=farmaexpress
COMPOSE="docker compose -f docker-compose.db.yml"
DUENO=$(stat -c %U:%G .)

if [ -z "${DB_ROOT_PASSWORD:-}" ]; then
  read -rsp "Contraseña actual de root de MySQL: " DB_ROOT_PASSWORD; echo
fi
if [ -z "${DB_APP_PASSWORD:-}" ]; then
  read -rsp "Contraseña actual del usuario '$APP_USER' (DB_PASSWORD de las otras EC2): " DB_APP_PASSWORD; echo
fi

anterior() { MYSQL_PWD="$DB_ROOT_PASSWORD" mysql -uroot -N "$@"; }
nuevo() { docker exec -i -e MYSQL_PWD="$DB_ROOT_PASSWORD" farmaexpress-mysql mysql -uroot -N "$@"; }

systemctl is-active --quiet mysqld || { echo "El MySQL de systemd no está corriendo: no hay nada que migrar."; exit 1; }
anterior -e 'SELECT 1' >/dev/null 2>&1 || { echo "La contraseña de root no es correcta."; exit 1; }
# Si esta no fuera la misma, las otras EC2 no podrían conectarse después del cambio.
MYSQL_PWD="$DB_APP_PASSWORD" mysql -h 127.0.0.1 -u"$APP_USER" -e 'SELECT 1' >/dev/null 2>&1 \
  || { echo "La contraseña de '$APP_USER' no es la que usan los microservicios."; exit 1; }

LIBRE=$(df --output=avail -BM / | tail -1 | tr -dc '0-9')
if [ "$LIBRE" -lt 4000 ]; then
  echo "Quedan ${LIBRE} MB libres y se necesitan unos 4000."
  echo "Amplía el disco a 20 GB (EC2 > Volúmenes > Modificar volumen), reinicia la instancia y repite."
  exit 1
fi

if ! docker compose version >/dev/null 2>&1; then
  bash deploy/ec2/instalar-docker.sh | grep "^==>"
fi
if docker volume inspect farmaexpress_mysql-data >/dev/null 2>&1; then
  echo "Ya existe el volumen farmaexpress_mysql-data (quizás de un intento anterior)."
  echo "Si estás seguro de que no tiene datos útiles:  docker volume rm farmaexpress_mysql-data"
  exit 1
fi

BASES=$(anterior -e "SELECT schema_name FROM information_schema.schemata WHERE schema_name LIKE 'farmaexpress\\_%'")
[ -n "$BASES" ] || { echo "No hay bases farmaexpress_* que migrar."; exit 1; }

# contar <anterior|nuevo>: una línea "base.tabla filas" por cada tabla.
contar() {
  local mysql=$1 tabla
  for tabla in $("$mysql" -e "SELECT CONCAT(table_schema, '.', table_name) FROM information_schema.tables
      WHERE table_schema LIKE 'farmaexpress\\_%' AND table_type = 'BASE TABLE' ORDER BY 1" </dev/null); do
    echo "$tabla $("$mysql" -e "SELECT COUNT(*) FROM \`${tabla%%.*}\`.\`${tabla#*.}\`" </dev/null)"
  done
}

echo "==> Descargando la imagen de MySQL 8.4 (la base sigue funcionando)"
docker pull -q mysql:8.4

echo "==> Contraseñas en db.env"
( umask 077; printf 'MYSQL_ROOT_PASSWORD=%s\nMYSQL_USER=%s\nMYSQL_PASSWORD=%s\n' "$DB_ROOT_PASSWORD" "$APP_USER" "$DB_APP_PASSWORD" > db.env )
chown "$DUENO" db.env

CONTENEDOR_CREADO=no
volver_al_anterior() {
  trap - ERR INT TERM
  echo
  echo "Algo falló: se vuelve al MySQL anterior."
  if [ "$CONTENEDOR_CREADO" = si ]; then
    $COMPOSE logs --tail 30 || true
    $COMPOSE down -v || true
  fi
  systemctl start mysqld
  anterior -e 'SET GLOBAL super_read_only = OFF; SET GLOBAL read_only = OFF' || true
  echo "La base quedó como antes. Revisa el error de arriba."
  exit 1
}
trap volver_al_anterior ERR INT TERM

mkdir -p /var/backups && chmod 700 /var/backups
RESPALDO=/var/backups/farmaexpress-$(date +%Y%m%d-%H%M%S).sql
echo "==> Respaldando en $RESPALDO:" $BASES
# Solo lectura mientras se copia: ningún pedido nuevo queda fuera del respaldo.
anterior -e 'SET GLOBAL super_read_only = ON'
contar anterior > "$RESPALDO.filas"
# shellcheck disable=SC2086
( umask 077; MYSQL_PWD="$DB_ROOT_PASSWORD" mysqldump -uroot --single-transaction --routines --triggers --events \
    --set-gtid-purged=OFF --databases $BASES > "$RESPALDO" )
tail -1 "$RESPALDO" | grep -q 'Dump completed'

echo "==> Cambiando el MySQL de systemd por el contenedor"
systemctl stop mysqld
CONTENEDOR_CREADO=si
$COMPOSE up -d --wait --wait-timeout 300

echo "==> Restaurando los datos"
nuevo < "$RESPALDO"
nuevo -e "GRANT ALL PRIVILEGES ON \`farmaexpress\\_%\`.* TO '$APP_USER'@'%'"

echo "==> Comprobando"
contar nuevo > "$RESPALDO.filas-docker"
diff "$RESPALDO.filas" "$RESPALDO.filas-docker"
docker exec -e MYSQL_PWD="$DB_APP_PASSWORD" farmaexpress-mysql \
  mysql -h 127.0.0.1 -u"$APP_USER" -e "SELECT COUNT(*) FROM $(echo "$BASES" | head -1).flyway_schema_history" >/dev/null
trap - ERR INT TERM
systemctl disable mysqld >/dev/null 2>&1

echo
$COMPOSE ps
echo
echo "Listo: MySQL corre con Docker Compose y las $(wc -l < "$RESPALDO.filas") tablas tienen las mismas filas que antes."
echo "Respaldo: $RESPALDO"
echo "Cierra la sesión y vuelve a entrar para usar docker sin sudo."
