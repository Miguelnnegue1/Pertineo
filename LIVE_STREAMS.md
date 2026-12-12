# Directos de grupo y escenario de PERTINEO

Los directos utilizan LiveKit como SFU WebRTC. Las llamadas P2P actuales se mantienen sin cambios. El anfitrión puede retransmitir con hasta ocho invitados adicionales en el escenario (nueve cámaras/micrófonos como máximo contando al anfitrión).

## 1. Configuración de LiveKit

Crea un proyecto en LiveKit Cloud o despliega un servidor LiveKit propio. Obtén:

- URL de servidor segura, por ejemplo `wss://<tu-proyecto>.livekit.cloud`
- API Key
- API Secret

Configura estas variables en Render, servicio `pertineo`:

- `LIVEKIT_URL`
- `LIVEKIT_API_KEY`
- `LIVEKIT_API_SECRET`

Las credenciales deben permanecer únicamente en el servidor. No las introduzcas en `index.html`, el navegador ni el repositorio. Para el servidor local de Windows, añade las mismas tres variables al archivo `.env` de la carpeta de la aplicación.

Para una instancia propia se necesita un dominio con TLS válido y puertos WebRTC/UDP accesibles. LiveKit incluye opciones TURN; revisa la guía oficial de despliegue antes de abrir el servicio a Internet.

## 2. Aplicar las migraciones de Supabase

En Supabase → SQL Editor, ejecuta en este orden los dos archivos del repositorio:

1. `supabase/migrations/20261212120000_group_live_streams.sql`
2. `supabase/migrations/20261212163000_group_live_speakers.sql`

La primera crea las sesiones y el chat. La segunda crea `group_live_participants` y las funciones protegidas para solicitar un sitio, invitar, aceptar/rechazar solicitudes, aceptar/rechazar invitaciones y listar el escenario.

No ejecutes estas migraciones desde un cliente público ni expongas una service-role key. El archivo `supabase-schema.sql` también contiene ambas partes para instalaciones nuevas que utilicen el esquema completo.

## 3. Reglas de participación

- Solo una persona miembro del grupo puede iniciar un directo, verlo, comentar o solicitar subir al escenario.
- El anfitrión es quien inicia el directo y mantiene el control para finalizarlo.
- Un miembro espectador puede pulsar **Solicitar unirme al directo**. Su micrófono y cámara siguen bloqueados hasta que el anfitrión acepte.
- El anfitrión puede invitar directamente desde la lista de miembros del mismo grupo.
- Las invitaciones reservan una plaza hasta que la persona las acepte o rechace.
- Se permiten como máximo ocho invitados adicionales. El anfitrión ocupa la novena plaza. Las aprobaciones e invitaciones se serializan en PostgreSQL para evitar superar el límite cuando llegan varias solicitudes a la vez.
- Los espectadores reciben permiso para enviar datos de chat/reacciones, pero no para publicar audio ni vídeo. Solo el anfitrión y los miembros con estado `accepted` reciben permisos multimedia.
- Cada recuadro de vídeo muestra el nombre de usuario del participante en su parte inferior.
- Al abandonar el escenario, la persona deja de ocupar una plaza y vuelve a entrar como espectador si permanece en el directo.
- Los comentarios y reacciones se guardan en Supabase y se difunden al instante por el canal de datos fiable de LiveKit. El sondeo periódico de respaldo recupera mensajes si un cliente pierde un paquete.
- Los comentarios aparecen en el panel lateral y como globos superpuestos en la parte inferior del vídeo; las reacciones se muestran también como emojis flotantes.
- El servidor renueva el pulso del anfitrión cada 20 segundos; las listas públicas solo muestran sesiones con pulso reciente.
- La versión actual no graba ni conserva repeticiones de los directos.

## 4. Endpoints de escenario

- `POST /api/live-stream/participants`: lista de anfitrión, invitados y solicitudes pendientes.
- `POST /api/live-stream/members`: lista de miembros disponibles para invitar; solo el anfitrión.
- `POST /api/live-stream/participant`: acciones `request`, `invite`, `approve`, `reject`, `accept`, `decline` y `leave`.
- `POST /api/live-stream/join`: emite permiso de publicación de audio/vídeo únicamente cuando la persona es anfitrión o ha sido aceptada.
- `POST /api/live-stream/chat`: historial y persistencia de comentarios/reacciones.

La autorización se comprueba en el servidor y en las funciones SQL. No se debe confiar en el estado visual del cliente.

## 5. Pruebas recomendadas

1. Un miembro inicia un directo en un grupo.
2. Otro miembro solicita subir al escenario: debe entrar solo como espectador hasta que el anfitrión acepte.
3. El anfitrión acepta la solicitud: el invitado vuelve a entrar con permisos de audio/vídeo y aparece su nombre en el recuadro.
4. El anfitrión invita a otro miembro del mismo grupo y este acepta la invitación.
5. Intenta invitar a alguien que no pertenece al grupo: debe rechazarse.
6. Ocupa las ocho plazas de invitado y comprueba que una novena solicitud/invitación no puede ser aprobada.
7. Publica comentarios y emojis desde dos cuentas y comprueba que aparecen en tiempo real sobre el vídeo y en el panel de chat.
8. Un invitado abandona el escenario: su plaza debe quedar libre.
9. Un miembro de otro grupo intenta entrar: el servidor debe devolver 403.
10. Finaliza el directo y comprueba que ya no se permite entrar.
11. Comprueba permisos de cámara/micrófono en Android, Windows y los navegadores compatibles.

## Referencias oficiales

- LiveKit JS SDK: https://docs.livekit.io/reference/client-sdk-js/
- LiveKit deployment: https://docs.livekit.io/transport/self-hosting/deployment/
- LiveKit access tokens: https://docs.livekit.io/frontends/reference/tokens-grants/
