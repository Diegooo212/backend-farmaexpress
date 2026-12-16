#!/usr/bin/env bash
# Arranca un broker y, si no logra iniciar, lo intenta de nuevo sin que el contenedor se caiga.
#
# Cada broker se registra en ZooKeeper mientras está vivo. Si se apaga de golpe (o junto con ZooKeeper), ese registro
# tarda unos 18 segundos en vencer y un broker que vuelve antes termina con NodeExistsException. Con una caída del
# contenedor, docker compose daría el clúster por fallido y no levantaría los microservicios que dependen de él.
set -u

detener() {
  # Apagado ordenado: Kafka entrega sus particiones y borra su registro de ZooKeeper.
  kill -TERM "$broker" 2>/dev/null
  wait "$broker"
  exit 0
}
trap detener TERM INT

while true; do
  /etc/confluent/docker/run &
  broker=$!
  wait "$broker"
  echo "===> El broker terminó (código $?). Se reintenta en 5 segundos."
  sleep 5 &
  broker=$!
  wait "$broker"
done
