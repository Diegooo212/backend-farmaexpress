package cl.farmaexpress.rabbitadmin.service;

import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

/**
 * Lee las DLQ de todos los microservicios y deja en el log cada mensaje no entregado: de qué cola venía, por qué
 * se rechazó, cuándo y su contenido. El mensaje vuelve a la DLQ, así se puede revisar en la consola de RabbitMQ.
 */
@Component
public class MonitorDlq {

	private static final Logger log = LoggerFactory.getLogger(MonitorDlq.class);

	private static final String SUFIJO_DLQ = ".dlq";

	private final RabbitManagementClient management;

	/** Cantidad de mensajes en la última lectura: si no cambió, no se vuelve a leer la cola. */
	private final Map<String, Integer> cantidades = new HashMap<>();

	/** Mensajes ya registrados que siguen en cada DLQ, para no repetirlos en el log. */
	private final Map<String, Set<String>> registrados = new HashMap<>();

	public MonitorDlq(RabbitManagementClient management) {
		this.management = management;
	}

	@Scheduled(initialDelayString = "${farmaexpress.rabbit.monitor-dlq-ms}", fixedDelayString = "${farmaexpress.rabbit.monitor-dlq-ms}")
	public void revisar() {
		try {
			management.colas().stream().filter(MonitorDlq::esDlq).forEach(this::revisarCola);
		}
		catch (RabbitAdminException e) {
			log.warn("No se pudieron revisar las DLQ: {}", e.getMessage());
		}
	}

	/** Solo colas clásicas: en una de quórum, devolver muchas veces un mensaje terminaría descartándolo. */
	private static boolean esDlq(Map<String, Object> cola) {
		return String.valueOf(cola.get("name")).endsWith(SUFIJO_DLQ) && "classic".equals(cola.get("type"));
	}

	private void revisarCola(Map<String, Object> cola) {
		String dlq = String.valueOf(cola.get("name"));
		int cantidad = cola.get("messages") instanceof Number n ? n.intValue() : 0;
		if (cantidad == cantidades.getOrDefault(dlq, 0)) {
			return;
		}
		List<Map<String, Object>> mensajes = cantidad == 0 ? List.of() : management.mirarMensajes(dlq);
		Set<String> anteriores = registrados.getOrDefault(dlq, Set.of());
		Set<String> actuales = new HashSet<>();
		for (Map<String, Object> mensaje : mensajes) {
			Map<?, ?> rechazo = rechazo(mensaje);
			String id = rechazo.get("time") + "|" + mensaje.get("payload");
			if (actuales.add(id) && !anteriores.contains(id)) {
				log.error("Mensaje no entregado en {}: venía de la cola {} (routing key {}), motivo {}. Contenido: {}", dlq,
						rechazo.get("queue"), rechazo.get("routing-keys"), rechazo.get("reason"), mensaje.get("payload"));
			}
		}
		registrados.put(dlq, actuales);
		cantidades.put(dlq, cantidad);
	}

	/** RabbitMQ anota en el header x-death de qué cola viene cada mensaje rechazado y por qué. */
	private static Map<?, ?> rechazo(Map<String, Object> mensaje) {
		if (mensaje.get("properties") instanceof Map<?, ?> propiedades && propiedades.get("headers") instanceof Map<?, ?> headers
				&& headers.get("x-death") instanceof List<?> historial && !historial.isEmpty()
				&& historial.get(0) instanceof Map<?, ?> ultimo) {
			return ultimo;
		}
		return Map.of();
	}
}
