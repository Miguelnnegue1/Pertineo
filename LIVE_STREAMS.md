# Directos en grupos de PERTINEO

Los directos utilizan LiveKit como SFU WebRTC. El proyecto conserva las llamadas P2P actuales para conversaciones pequeñas; los directos usan salas LiveKit separadas.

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

## 2. Aplicar la migración de Supabase

En Supabase → SQL Editor, ejecuta el contenido de:

`supabase/migrations/20261212120000_group_live_streams.sql`

La migración crea:
- `group_live_streams`: sesiones de directo, anfitrión, sala y estado.
- `group_live_chat`: comentarios y reacciones.
- `read_group_live_chat(uuid)`: lectura protegida del historial reciente.
- Políticas RLS para que solo los miembros de cada grupo puedan ver, iniciar y participar en sus directos.

No ejecutes la migración desde un cliente público ni expongas una service-role key.

## 3. Funcionamiento

- Cualquier miembro del grupo puede iniciar un directo.
- Solo el anfitrión recibe permisos de publicación de audio y vídeo.
- Los espectadores reciben permisos de suscripción y de datos para comentarios/reacciones.
- El servidor renueva el pulso del anfitrión cada 20 segundos; las listas públicas solo muestran sesiones con pulso reciente.
- El anfitrión puede finalizar su sesión desde la interfaz.
- Si falta alguna de las tres variables LiveKit, la interfaz informa de que el servicio aún no está configurado.

## 4. Pruebas recomendadas

1. Un miembro inicia un directo en un grupo.
2. Otro miembro del mismo grupo entra como espectador y ve el vídeo/audio.
3. Un miembro de otro grupo intenta entrar: el servidor debe devolver 403.
4. Inicia un segundo directo simultáneo en el mismo grupo: la base de datos debe impedirlo.
5. Deja una emisión sin heartbeat durante más de 60 segundos e inicia otra: la función de limpieza debe cerrar la sesión anterior.
4. El espectador comenta y envía reacciones; el anfitrión y otros espectadores los reciben.
7. El anfitrión finaliza el directo y ya no se permite entrar.
8. Comprueba permisos de cámara/micrófono en Android, Windows y los navegadores compatibles.

## Referencias oficiales

- LiveKit JS SDK: https://docs.livekit.io/reference/client-sdk-js/
- LiveKit deployment: https://docs.livekit.io/transport/self-hosting/deployment/
- LiveKit access tokens: https://docs.livekit.io/frontends/reference/tokens-grants/
