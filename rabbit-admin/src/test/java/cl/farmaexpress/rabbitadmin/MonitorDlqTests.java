package cl.farmaexpress.rabbitadmin;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import java.util.List;
import java.util.Map;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;
import org.springframework.http.HttpStatus;

import cl.farmaexpress.rabbitadmin.service.MonitorDlq;
import cl.farmaexpress.rabbitadmin.service.RabbitAdminException;
import cl.farmaexpress.rabbitadmin.service.RabbitManagementClient;

/** Cada mensaje de una DLQ queda una vez en el log, con su origen y motivo. */
@ExtendWith(OutputCaptureExtension.class)
class MonitorDlqTests {

	private static final String DLQ = "notifications.recetas.dlq";

	private final RabbitManagementClient management = mock(RabbitManagementClient.class);
	private final MonitorDlq monitor = new MonitorDlq(management);

	private static Map<String, Object> cola(String nombre, String tipo, int mensajes) {
		return Map.of("name", nombre, "type", tipo, "messages", mensajes);
	}

	private static Map<String, Object> mensaje(String cuerpo, long hora) {
		return Map.of("payload", cuerpo, "properties", Map.of("headers", Map.of("x-death", List.of(Map.of("queue",
				"notifications.recetas", "reason", "rejected", "routing-keys", List.of("receta.estado-cambiado"), "time", hora)))));
	}

	@Test
	void registraCadaMensajeUnaSolaVez(CapturedOutput salida) {
		when(management.colas()).thenReturn(List.of(cola(DLQ, "classic", 1), cola("notifications.recetas", "classic", 4)));
		when(management.mirarMensajes(DLQ)).thenReturn(List.of(mensaje("{\"recetaId\":1}", 100)));
		monitor.revisar();
		monitor.revisar();
		verify(management, times(1)).mirarMensajes(anyString());

		when(management.colas()).thenReturn(List.of(cola(DLQ, "classic", 2)));
		when(management.mirarMensajes(DLQ)).thenReturn(List.of(mensaje("{\"recetaId\":1}", 100), mensaje("{\"recetaId\":2}", 200)));
		monitor.revisar();

		assertThat(salida).containsOnlyOnce("Contenido: {\"recetaId\":1}").containsOnlyOnce("Contenido: {\"recetaId\":2}")
			.contains("venía de la cola notifications.recetas", "receta.estado-cambiado", "rejected");
	}

	@Test
	void ignoraLasColasVaciasYLasDeQuorum() {
		when(management.colas()).thenReturn(List.of(cola(DLQ, "classic", 0), cola("otra.dlq", "quorum", 3)));
		monitor.revisar();
		verify(management, never()).mirarMensajes(anyString());
	}

	@Test
	void sigueFuncionandoSiRabbitNoResponde(CapturedOutput salida) {
		when(management.colas()).thenThrow(new RabbitAdminException(HttpStatus.SERVICE_UNAVAILABLE, "sin conexión"));
		monitor.revisar();
		assertThat(salida).contains("No se pudieron revisar las DLQ: sin conexión");
	}
}
