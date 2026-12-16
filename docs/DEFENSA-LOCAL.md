# Defensa en local: qué mostrar en cada indicador

AWS ya no está disponible, así que todo corre en el PC con Docker Compose. Microsoft Entra ID (el login) sí sigue en la
nube: **se necesita internet**.

| Qué | Dirección |
|---|---|
| Tienda y panel | http://localhost:5173 |
| Consola de RabbitMQ | http://localhost:15672 (farmaexpress / farmaexpress) |
| Kafka UI | http://localhost:8090 |

## Antes de presentar

1. Doble clic en `BACKEND/iniciar-todo.cmd`, unos 10 minutos antes (demora cerca de 2). Debe terminar en **TODO LISTO**.
2. Cierra otros programas pesados: el sistema usa unos 5 GB de memoria.
3. Entra a la tienda con cada cuenta (Cliente, Operador, Admin). Con ventanas de incógnito distintas quedan las tres
   abiertas a la vez.
4. Deja abierta una terminal en la carpeta `BACKEND`.

## Indicadores

### IE1 · Backend completo (11%)
```bash
docker compose ps
```
Los 9 microservicios en `healthy`. Si pide ver las pruebas: `.\mvnw.cmd test`
(tarda varios minutos: mejor correrlas antes y mostrar el resultado).

### IE2 · Frontend completo (9%)
Catálogo → producto → carrito → pago → *Mis pedidos*. Después el panel con Operador (recetas y pedidos) y con
Admin, que además ve inventario, analítica, medios de pago, RabbitMQ y Kafka.

### IE3 · Login con Entra ID (6%)
Iniciar sesión con las tres cuentas: cada una ve opciones distintas. Con F12 → **Red** se ve la ida a
`login.microsoftonline.com` con `code_challenge` (PKCE). El token se abre en https://jwt.ms.

### IE4 · El backend valida el JWT (6%)
```bash
curl.exe -i http://localhost:8080/api/bff/orders
curl.exe -i -H "Authorization: Bearer abc.def.ghi" http://localhost:8080/api/bff/orders
```
Ambos responden **401**. Con sesión iniciada la misma ruta responde **200** (F12 → Red), y una cuenta Cliente que entra a
`/kafka` vuelve al inicio. La validación está en `bff/.../config/EntraJwtConfig.java`: firma, emisor, audiencia y vigencia.

### IE5 · Base de datos (6%)
Haz una compra y muestra el pedido guardado:
```bash
docker exec -it farmaexpress-mysql mysql -uroot -p farmaexpress_bff
```
La contraseña es `MYSQL_ROOT_PASSWORD` del archivo `.env`.
```sql
SELECT id, estado, total, metodo_pago, creado_en FROM pedidos ORDER BY id DESC LIMIT 5;
```
CRUD en la interfaz: Admin → Catálogo → crear, editar y eliminar un producto. En el código: `domain/` (entidades y
repositorios) y `db/migration/` (Flyway).

### IE6 · Clúster RabbitMQ con Docker Compose (8%)
```bash
docker exec farmaexpress-rabbitmq1 rabbitmqctl cluster_status
```
En *Running Nodes* aparecen `rabbit@rabbitmq1` y `rabbit@rabbitmq2`. También en la consola, pestaña *Overview*.

### IE7 · Microservicios y colas (12%)
Haz una compra: el pedido pasa a *Pagado* y llega el aviso a la campana. Eso ocurrió por el evento `pago.aprobado`, que
leen tres servicios (bff, inventory y notifications). Para ver un mensaje esperando en la cola:
```bash
docker stop farmaexpress-notifications
```
Compra otra vez: en la consola, *Queues* → `notifications.pagos-aprobados` queda con 1 mensaje. Al encenderlo se procesa y
aparece el aviso:
```bash
docker start farmaexpress-notifications
```

### IE8 · Mensajes no entregados y DLQ (6%)
En la consola: *Exchanges* → `farmaexpress.eventos` → **Publish message**.
- *Routing key*: `receta.estado-cambiado`
- *Properties*: `content_type` = `application/json`
- *Payload*:
```json
{"eventoId":"demo-dlq-1","recetaId":99,"cuentaId":null,"estado":"VALIDADA","fecha":"2026-12-16T12:00:00Z"}
```
El evento no dice de quién es la receta, así que `notifications` lo rechaza y termina en `notifications.recetas.dlq`. A los
pocos segundos, `rabbit-admin` lee esa DLQ y lo deja en el log:
```bash
docker logs --tail 20 farmaexpress-notifications
docker logs --tail 5 farmaexpress-rabbit-admin
```
El segundo muestra `Mensaje no entregado en notifications.recetas.dlq: venía de la cola..., motivo rejected`. Para repetir la
demostración cambia el `eventoId`.

### IE9 · Administrador de RabbitMQ (6%)
Admin → **RabbitMQ**: crear la cola `examen.pruebas`, crear el exchange `examen.eventos`, conectarlos con un binding,
mostrarlos en la consola y eliminarlos. Las colas con candado no se pueden eliminar.

### IE10 · Kafka con 3 ZooKeeper y 3 brokers (15%)
Abrir `docker-compose.kafka.yml` y mostrar:
```bash
docker compose -f docker-compose.kafka.yml ps
docker exec farmaexpress-kafka1 bash /scripts/kafka.sh describir
```
Cada tópico con 3 particiones, 3 réplicas y sus líderes repartidos. Tolerancia a fallos: `docker stop farmaexpress-kafka2`,
repetir el segundo comando (otro broker toma el liderazgo y quedan 2 réplicas en `Isr`), hacer una compra y
`docker start farmaexpress-kafka2`.

### IE11 · Microservicios y tópicos (10%)
Admin → **Analítica en vivo** abierta; en otra ventana, una compra. Aparece en segundos con su partición y offset. La leen
dos grupos: `analytics-ventas` y `catalog-ventas` (*Más vendidos* del catálogo). En Kafka UI → *Consumers* se ve el lag.

### IE12 · Administrador de Kafka (5%)
Admin → **Kafka**: crear un tópico (3 particiones, 3 réplicas), cambiar su retención, crear el consumer group
`auditoria-ventas` sobre `farmaexpress.ventas`, mostrar su lag y eliminar ambos.

## Si algo falla

| Síntoma | Solución |
|---|---|
| Un contenedor no está `healthy` | `docker logs farmaexpress-<nombre>` y `docker compose restart <nombre>` |
| Un broker de Kafka tarda en arrancar tras apagar el PC | Esperar: reintenta solo hasta que vence su registro anterior (menos de un minuto) |
| El puerto 5173 está ocupado | Cerrar la terminal donde quedó corriendo `npm run dev` |
| Un producto sin stock en una farmacia | Admin → Inventario y lotes → ingresar un lote nuevo |
| Apagar todo sin perder datos | `docker compose stop` (nunca `down -v`, que borra los datos) |
