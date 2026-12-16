# Despliegue del examen final: toda la solución con Docker Compose

Hasta la evaluación anterior, `farmaexpress-bff`, `farmaexpress-microservicios` y `farmaexpress-db` corrían con
systemd. Con estos pasos las 5 EC2 quedan con Docker Compose:

| EC2 | Archivo | Qué levanta |
|---|---|---|
| `farmaexpress-bff` (IP elástica) | `docker-compose.bff.yml` | bff |
| `farmaexpress-microservicios` | `docker-compose.microservicios.yml` | catalog, prescriptions |
| `farmaexpress-db` | `docker-compose.db.yml` | MySQL 8.4 |
| `farmaexpress-mensajeria` | `docker-compose.nube.yml` | RabbitMQ (2 nodos), notifications, payments, inventory, rabbit-admin |
| `farmaexpress-kafka` | `docker-compose.kafka-nube.yml` | 3 ZooKeeper, 3 brokers, Kafka UI, analytics, kafka-admin |

Las IP privadas, los puertos y los grupos de seguridad no cambian.

## 0. Antes de empezar

1. Sube a GitHub los cambios del backend y del frontend.
2. **Start Lab** y espera a que las 5 EC2 estén *En ejecución*.
3. Revisa el disco de `farmaexpress-db`, `farmaexpress-microservicios` y `farmaexpress-bff`. En cada una:

```bash
df -h /
```

Se necesitan unos **4 GB libres** (columna *Avail*). Si hay menos: EC2 → **Volúmenes** → el volumen de esa
instancia → **Acciones → Modificar volumen** → **20 GiB**. Luego reinicia la instancia (**Estado de la instancia →
Reiniciar**) y vuelve a revisar. Los scripts también lo comprueban y no tocan nada si falta espacio.

## 1. Base de datos (`farmaexpress-db`)

```bash
sudo dnf install -y git
git clone https://github.com/Diegooo212/backend-farmaexpress.git
cd backend-farmaexpress
sudo bash deploy/ec2/migrar-mysql-docker.sh
```

Pide las dos contraseñas que ya usa MySQL: la de **root** y la del usuario **farmaexpress** (la misma `DB_PASSWORD` de
las otras EC2). El script respalda las bases, levanta MySQL en Docker, restaura los datos y compara cuántas filas tiene
cada tabla. Si algo no calza, vuelve solo al MySQL anterior. La tienda queda sin base cerca de un minuto.

Debe terminar con `Listo: MySQL corre con Docker Compose y las N tablas tienen las mismas filas que antes.`

## 2. Microservicios (`farmaexpress-microservicios`)

```bash
cd backend-farmaexpress && git pull
sudo bash deploy/ec2/migrar-a-docker.sh microservicios
```

Usa la configuración que ya está en `/etc/farmaexpress/farmaexpress.env`. Tarda varios minutos en compilar; mientras
tanto la versión actual sigue funcionando. Si los contenedores no quedan sanos, vuelve a systemd.

## 3. BFF (`farmaexpress-bff`)

```bash
cd backend-farmaexpress && git pull
sudo sed -i 's#^CORS_ORIGINS=.*#CORS_ORIGINS=https://main.d1gism6shpd81i.amplifyapp.com#' /etc/farmaexpress/farmaexpress.env
sudo bash deploy/ec2/migrar-a-docker.sh bff
```

## 4. Administrador de Kafka (`farmaexpress-kafka`)

Versión nueva, que permite crear consumer groups:

```bash
cd backend-farmaexpress && git pull
docker compose -f docker-compose.kafka-nube.yml up -d --build kafka-admin
```

## 5. API Gateway: una ruta por endpoint y CORS solo para Amplify

En **AWS CloudShell**:

```bash
rm -rf backend-farmaexpress
git clone https://github.com/Diegooo212/backend-farmaexpress.git
cd backend-farmaexpress/deploy/api-gateway
export API_ID=7x1481plk6
export EC2_HOST=52.44.208.17
export FRONTEND_ORIGIN=https://main.d1gism6shpd81i.amplifyapp.com
bash actualizar-rutas.sh
bash actualizar-cors.sh
```

Crea las rutas explícitas de RabbitMQ, Kafka y analítica y después elimina las 8 comodín (`{proxy+}`). Quedan 68 rutas.

## 6. Frontend en Amplify

En **AWS CloudShell**:

```bash
cd ~ && rm -rf frontend-farmaexpress
git clone https://github.com/Diegooo212/frontend-farmaexpress.git && cd frontend-farmaexpress
export API_URL=https://7x1481plk6.execute-api.us-east-1.amazonaws.com
export AZURE_TENANT_ID=877c9191-0be9-47e2-9bb9-2f7afa2b8acd
export AZURE_CLIENT_ID=0d786860-1d75-4337-8bef-dab0ccbf58d8
export AZURE_API_CLIENT_ID=4be1ea5d-0a74-4d56-8f00-6ce68a8e4b5b
export APP_ID=d1gism6shpd81i
bash deploy/publicar-amplify.sh
```

## 7. Prueba final

- [ ] En las 5 EC2, `docker ps` muestra sus contenedores *healthy*.
- [ ] Inicio de sesión con las cuentas Cliente, Operador y Admin: cada una ve su panel.
- [ ] Una compra llega a *Mis pedidos*, a la campana y a *Analítica en vivo*.
- [ ] Panel → **Kafka**: crear el grupo `auditoria-ventas` sobre `farmaexpress.ventas` y eliminarlo.
- [ ] Panel → **RabbitMQ**: crear y eliminar una cola.

## Mostrar el pedido en la consola de la base

En `farmaexpress-db` (pide la contraseña del usuario farmaexpress):

```bash
docker exec -it farmaexpress-mysql mysql -ufarmaexpress -p farmaexpress_bff
```

```sql
SELECT id, estado, total, metodo_pago, creado_en FROM pedidos ORDER BY id DESC LIMIT 5;
SELECT pedido_id, nombre, cantidad, precio_unitario FROM pedido_items ORDER BY id DESC LIMIT 5;
```

## Después de la migración

| Para | Comando (en la EC2, dentro de `backend-farmaexpress`) |
|---|---|
| Publicar una versión nueva | `git pull && docker compose -f docker-compose.bff.yml up -d --build` (o el archivo de esa EC2) |
| Cambiar una variable | editar `bff.env` o `microservicios.env` y repetir `docker compose -f ... up -d` |
| Ver el estado / los logs | `docker compose -f ... ps` / `docker compose -f ... logs -f` |

Al reiniciar el lab, los contenedores arrancan solos (`restart: unless-stopped`).

**Volver atrás.** Los servicios antiguos quedan detenidos, no borrados. BFF o microservicios:
`docker compose -f docker-compose.bff.yml down`, `rm bff.env` y `sudo systemctl enable --now farmaexpress-bff`.
Base de datos: `docker compose -f docker-compose.db.yml down` y `sudo systemctl enable --now mysqld` (con los datos que
había al migrar; lo vendido después queda solo en el contenedor). Nunca uses `down -v` en la base: borra los datos.
