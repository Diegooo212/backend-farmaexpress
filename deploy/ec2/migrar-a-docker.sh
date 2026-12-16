#!/usr/bin/env bash
# Pasa una EC2 que corría con systemd (instalar-ec2.sh) a Docker Compose, sin perder la configuración.
# Se ejecuta UNA vez, conectado a la EC2, desde la carpeta del repo clonado (después de "git pull"):
#   sudo bash deploy/ec2/migrar-a-docker.sh bff
#   sudo bash deploy/ec2/migrar-a-docker.sh microservicios
#
# 1. Instala Docker si falta.
# 2. Copia /etc/farmaexpress/farmaexpress.env a <rol>.env.
# 3. Construye las imágenes con los servicios actuales todavía funcionando.
# 4. Detiene los servicios systemd y levanta los contenedores. Si no quedan sanos, vuelve a systemd.
set -euo pipefail

ROL=${1:-}
case "$ROL" in
  bff) SERVICIOS="bff" ;;
  microservicios) SERVICIOS="catalog prescriptions" ;;
  *) echo "Uso: sudo bash deploy/ec2/migrar-a-docker.sh bff|microservicios"; exit 1 ;;
esac
[ "$(id -u)" = 0 ] || { echo "Ejecútalo con sudo."; exit 1; }

cd "$(dirname "$0")/../.."
COMPOSE="docker compose -f docker-compose.$ROL.yml"
ORIGEN=/etc/farmaexpress/farmaexpress.env
DUENO=$(stat -c %U:%G .)

for svc in $SERVICIOS; do
  [ -f "/etc/systemd/system/farmaexpress-$svc.service" ] \
    || { echo "Esta EC2 no tiene el servicio farmaexpress-$svc: ¿es la de $ROL?"; exit 1; }
done
[ -f "$ORIGEN" ] || { echo "No existe $ORIGEN."; exit 1; }

# Las imágenes de Java y la caché de Maven ocupan unos 3 GB (más 2 GB de swap si falta).
LIBRE=$(df --output=avail -BM / | tail -1 | tr -dc '0-9')
if [ "$LIBRE" -lt 4000 ]; then
  echo "Quedan ${LIBRE} MB libres y se necesitan unos 4000."
  echo "Amplía el disco a 20 GB (EC2 > Volúmenes > Modificar volumen), reinicia la instancia y repite."
  exit 1
fi

if ! docker compose version >/dev/null 2>&1; then
  bash deploy/ec2/instalar-docker.sh | grep "^==>"
fi

echo "==> Configuración: $ORIGEN -> $ROL.env"
# systemd quita las comillas que rodean un valor; Docker (formato raw) no, así que se quitan aquí.
( umask 077; grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$ORIGEN" | sed -E "s/^([^=]+)=\"(.*)\"\s*$/\1=\2/; s/^([^=]+)='(.*)'\s*$/\1=\2/" > "$ROL.env" )
chown "$DUENO" "$ROL.env"
# Si la construcción falla, la EC2 sigue con systemd: sin este archivo, desplegar.sh funciona como siempre.
trap 'rm -f "$ROL.env"' ERR

echo "==> Construyendo: $SERVICIOS (varios minutos; la tienda sigue funcionando)"
for svc in $SERVICIOS; do $COMPOSE build "$svc"; done

volver_a_systemd() {
  echo
  echo "Algo falló: se vuelve a los servicios systemd."
  $COMPOSE logs --tail 40 || true
  $COMPOSE down || true
  for svc in $SERVICIOS; do systemctl start "farmaexpress-$svc"; done
  rm -f "$ROL.env"
  echo "La EC2 quedó como antes. Revisa el error de arriba."
}
trap volver_a_systemd ERR

echo "==> Cambiando systemd por Docker"
for svc in $SERVICIOS; do systemctl stop "farmaexpress-$svc"; done
$COMPOSE up -d --wait --wait-timeout 300
trap - ERR
# Los contenedores arrancan solos con la EC2 (restart: unless-stopped); los servicios antiguos ya no.
for svc in $SERVICIOS; do systemctl disable "farmaexpress-$svc" >/dev/null 2>&1; done

echo
$COMPOSE ps
echo
echo "Listo: $SERVICIOS corre con Docker Compose."
echo "Cierra la sesión y vuelve a entrar para usar docker sin sudo."
echo "Para publicar una versión nueva:  git pull && $COMPOSE up -d --build"
