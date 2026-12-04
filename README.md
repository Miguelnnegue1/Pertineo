# Pertineo

Aplicación web progresiva, escritorio Windows y Android. El backend de datos puede ejecutarse en este PC con Supabase local y Docker; la interfaz y la API de Pertineo se sirven desde Node.js.

La interfaz usa superficies claras en gris (`#F0F2F5`) y blanco, con acentos verdes lima y esmeralda inspirados en la imagen de referencia. Los iconos son propios y usan un estilo de mensajería consistente; no son copias exactas de los de WhatsApp.

## Acceso desde cualquier red

Para que Web y Android funcionen fuera de la red local, despliega el servicio Node de Pertineo en un host público HTTPS. El archivo `render.yaml` permite crear el servicio en Render desde un repositorio Git conectado a Render:

1. Sube el proyecto a un repositorio privado de GitHub y crea un **Blueprint** en Render seleccionando ese repositorio.
2. Al crear el servicio, configura `SUPABASE_URL` y `SUPABASE_ANON_KEY` con los valores públicos del proyecto Supabase alojado. No configures una clave `service_role`.
3. Espera al despliegue. La URL pública de este servicio es `https://pertineo-tghl.onrender.com`.
4. Cuando la URL responda correctamente, ábrela para usar la Web. Para compilar Android con este servicio ejecuta `npm run build:android -- -ServerUrl https://pertineo-tghl.onrender.com` y copia `dist/android/Pertineo-debug.apk`. No uses `localhost` ni una IP privada en una versión distribuida.
5. En Supabase Auth, permite la URL HTTPS de Render en **Redirect URLs**. Para Google, el cliente OAuth debe autorizar como callback la URL que Supabase muestra para el proveedor (normalmente `https://<project-ref>.supabase.co/auth/v1/callback`); la URL de Render no sustituye ese callback.

El backend alojado recibe las solicitudes de Web y Android, y Supabase conserva los datos compartidos. Windows ejecuta su API dentro de la propia app y también conecta directamente con el proyecto Supabase; no necesita que los otros dispositivos estén en la misma red. Todas las apps necesitan conexión a Internet: esta configuración elimina la dependencia de la Wi-Fi del PC, no habilita uso sin conexión. El plan gratuito de Render puede suspender el servicio tras inactividad y tardar en responder al primer acceso.

### Estado del despliegue

Última comprobación: 4 de diciembre de 2026. Render ya muestra **Live** y `https://pertineo-tghl.onrender.com/` responde **HTTP 200**. El comando de inicio del servicio se cambió a `HOST=0.0.0.0 node server.js` para evitar tanto la dependencia de `scripts/build-web.js` ausente en la fuente conectada como la escucha exclusiva en `127.0.0.1`. Sin embargo, la rama `main` conectada en GitHub (commit `40e459b`) solo contiene `README.md`, `index.html`, `index.js`, `package.json` y `server.js`: las solicitudes de `native-auth.js`, `firebase-client.js`, `service-worker.js` y `pertineo-logo.png` siguen devolviendo HTTP 500. Por tanto, el 503 del servidor está corregido, pero la autenticación y los recursos web no se consideran verificados hasta sincronizar los archivos actuales del proyecto con GitHub y volver a desplegar. Los paquetes actualizados están en `APPS`.

Para completar la recuperación:

1. Sincroniza con la rama conectada en GitHub los archivos actuales del proyecto, incluidos `native-auth.js`, `firebase-client.js`, `service-worker.js` y `pertineo-logo.png`, y vuelve a desplegar.
2. Comprueba en Render que el despliegue quede **Live** y que la raíz y esos cuatro recursos respondan sin errores. El comando de inicio actual es `HOST=0.0.0.0 node server.js`; Render proporciona `PORT`.
3. En **Environment**, confirma que `SUPABASE_URL` y `SUPABASE_ANON_KEY` estén configuradas con la URL del proyecto Supabase y su clave pública `anon`/`publishable`. No uses `service_role`.
4. En Supabase Auth, incluye `https://pertineo-tghl.onrender.com` en las URL de retorno permitidas. Para Google, configura además el callback de Supabase que aparece en el proveedor de Google.

## Servidor local

Para Supabase local requiere Node.js 20.6 o posterior y Docker Desktop instalado e iniciado. La primera instalación descarga imágenes; después, la base de datos, autenticación y archivos se ejecutan localmente y persisten en el volumen de Docker.

Para iniciar directamente el servidor web con la configuración de `.env`, ejecuta `npm run dev` y abre <http://127.0.0.1:3000>. Este comando también copia `.env` a `%APPDATA%\Pertineo` para la app de Windows y escucha en la red local para Android. Usa solo una red Wi-Fi privada de confianza y no publiques el puerto en Internet. Para iniciar Supabase local junto con la app, usa `npm run start:local`.

1. Instala las dependencias del proyecto con `npm install`.
2. Ejecuta `npm run start:local`. El comando inicia Supabase local, toma su URL y clave pública y las guarda en `.env`; no copia claves service-role. Después inicia el servidor web de Pertineo.
3. Abre <http://127.0.0.1:3000>. Supabase Studio local está en <http://127.0.0.1:54323>; los correos de prueba aparecen en Inbucket, en el puerto `54324`.

El esquema local se aplica desde `supabase/migrations`. Las cuentas por correo no requieren confirmación en este entorno. El inicio por teléfono/SMS no está disponible. Los datos de una cuenta Supabase remota no se copian: el servidor local comienza con una base de datos independiente. Para detener la base sin borrar sus datos, ejecuta `npm run db:stop`.

Para usar un proyecto Supabase alojado, configura su URL y clave pública `anon`/`publishable` en `.env` y ejecuta `npm run dev`; no uses `npm run start:local`, que inicia Supabase local y reemplaza esos valores. Nunca pongas una clave `service_role` en `.env` ni en la app.

`npm run start:local` configura el servidor para la red local para que Android pueda conectarse. Usa una red Wi-Fi privada de confianza; permite los puertos `3000` (Pertineo) y `54321` (API local) solo en la red privada si el Firewall de Windows lo solicita. No publiques estos puertos en Internet. El PC debe permanecer encendido para que la versión Android y la web alojada en él funcionen.

La app no usa servicios remotos para cuentas, grupos, chats ni archivos cuando está conectada a esta instalación local. La generación de tests temáticos puede usar OpenAI si configuras `OPENAI_API_KEY`; también admite un endpoint local compatible con OpenAI mediante `OPENAI_BASE_URL` (por ejemplo, Ollama). Si no configuras un modelo, los tests personalizados siguen disponibles y la generación temática se desactiva. Traducción automática y notificaciones push son opcionales.

La app admite inicio de sesión/registro por correo y Google; no ofrece inicio por teléfono ni SMS. Para Google, habilita el proveedor en Supabase Auth, configura las credenciales OAuth de Google y permite el retorno web de la app y `com.pertineo.app://auth/callback` en las URL de redirección. La URL de callback que Google debe aceptar es la que muestra Supabase en la configuración del proveedor.

La sesión se conserva en el almacenamiento local de cada navegador/app mediante el refresh token y se renueva al volver a abrirla o cuando caduca el token de acceso. Se mantiene en ese dispositivo mientras el usuario no cierre sesión, no borre los datos de la app y Supabase no revoque/venza la sesión según su política; no es posible garantizar una sesión literalmente ilimitada. El acceso lateral muestra «Perfil» y «Inicia sesión» cuando no hay sesión; al iniciar sesión muestra el nombre y la foto guardados en el perfil y cambia el estado a «Sesión iniciada».

En el proyecto Supabase alojado está activada la confirmación por correo. Por eso, al registrarse se crea la cuenta, pero el inicio de sesión queda pendiente hasta introducir el código recibido por correo. Pertineo guarda localmente el correo pendiente para que se pueda retomar esa verificación después de cerrar y volver a abrir la app. Si ya confirmaste el correo desde su enlace, puedes elegir «Ya confirmé mi correo» e iniciar sesión con tu contraseña. Al confirmar o iniciar sesión, la app guarda el refresh token y restaura la sesión en siguientes aperturas. Si se desinstala la app o se borran sus datos, habrá que iniciar sesión de nuevo. El servidor valida las sesiones, aplica límites básicos por IP/usuario y autoriza las APIs de tests para el propietario del grupo. No se usa una clave service-role.

## Versiones

- **Web/PWA:** ejecuta `npm run build:web`; el paquete de la web queda en `dist/web`. Para usar todas las funciones con datos locales, arranca el servidor con `npm run start:local` y visita <http://127.0.0.1:3000>.
- **Windows:** ejecuta `npm run build:windows`; el ejecutable portátil se genera en `dist/windows`. Usa el `.env` sincronizado en `%APPDATA%\Pertineo` por `npm run dev`. La app de escritorio usa el puerto `3100`, independiente del servidor web.
- **Android:** para desarrollo local puedes compilar con una URL HTTP de la LAN. Para distribuir la app usa `npm run build:android -- -ServerUrl https://pertineo-tghl.onrender.com`. El APK de depuración se copia a `dist/android/Pertineo-debug.apk`. La app necesita Internet y que el backend público/Supabase estén disponibles; no necesita la Wi-Fi del PC ni que los dispositivos estén en la misma red.

La interfaz web y la de Windows comparten un diseño adaptable: en pantallas amplias usa navegación lateral y varias columnas; en tablets y móviles reorganiza el contenido, cambia la navegación y evita el desplazamiento horizontal.

## Notificaciones push en segundo plano

Las notificaciones usan una PWA y una Edge Function; la clave service-role permanece en el entorno administrado de Supabase y nunca se configura en el servidor Node ni se envía al navegador. Para activarlas:

1. Genera un par de claves VAPID con `npx web-push generate-vapid-keys`. Copia la clave pública a `PUSH_VAPID_PUBLIC_KEY` en `.env`; reserva la privada para los secretos de Supabase.
2. Genera un secreto aleatorio de al menos 32 bytes, por ejemplo con `node -e "console.log(require('node:crypto').randomBytes(32).toString('base64url'))"`. Ponlo como `PUSH_DISPATCH_SECRET` en `.env` y configúralo también como secreto de la Edge Function.
3. Aplica la versión actualizada de `supabase-schema.sql`. Despliega la función desde la raíz con `supabase functions deploy dispatch-group-push --no-verify-jwt`; la función valida su propio `PUSH_DISPATCH_SECRET`.
4. Configura los secretos de la función: `PUSH_DISPATCH_SECRET`, `PUSH_VAPID_PUBLIC_KEY`, `PUSH_VAPID_PRIVATE_KEY` y `PUSH_VAPID_SUBJECT` (por ejemplo, `mailto:admin@tu-dominio.example`). Reinicia el servidor Node para que lea las variables de `.env`.
5. Sirve la app por HTTPS (localhost/127.0.0.1 sirve para desarrollo), inicia sesión, abre **Perfil → Notificaciones** y activa los avisos. En iPhone, primero añade Pertineo a la pantalla de inicio; iOS requiere una PWA instalada para Web Push.

La tabla `push_subscriptions` solo permite a cada usuario gestionar sus propios endpoints. La Edge Function valida la pertenencia al grupo y excluye al remitente. El contenido del mensaje no viaja en el push: la notificación muestra un texto genérico y al tocarla abre el grupo tras iniciar sesión si hace falta. Push depende de permisos del navegador y del sistema, HTTPS, despliegue de la Edge Function, VAPID y conectividad del proveedor; no garantiza entrega instantánea. Sin esas variables, la opción se mantiene desactivada y los mensajes siguen enviándose normalmente.

El idioma se detecta automáticamente desde las preferencias del sistema/navegador, sin selector manual. El español se sirve directamente; para otros idiomas, el servidor traduce solo textos de la interfaz mediante Google Cloud Translation y mantiene el contenido de chats, estados, nombres, preguntas y respuestas fuera de esas solicitudes. Si la clave falta o la traducción falla, la interfaz vuelve al español. La traducción depende de la cobertura del proveedor, conexión a Internet y una clave de API con facturación/configuración adecuadas; no garantiza todos los idiomas o variantes del sistema. Restringe la clave de Google a Cloud Translation y configura cuotas/presupuestos antes de publicar el endpoint.

La clave `SUPABASE_ANON_KEY` es pública y se inserta en el HTML servido, junto con la URL del proyecto. No pongas secretos en ella. Email y teléfono permanecen en `auth.users`; `public_profiles` expone solo nombre de usuario y una clave opaca de foto, sin ID de usuario, y filtra las fichas según la visibilidad elegida (público, miembros de sus grupos o privada). Esta preferencia controla la ficha pública; el nombre puede seguir apareciendo junto a mensajes y estados para los miembros del grupo. Los perfiles existentes conservan el valor público predeterminado para no cambiar el acceso al actualizar. Los avatares se suben al bucket público `avatars` mediante una API que valida sesión, límite de 3 MB y firma/mime JPEG, PNG o WebP; RLS asocia cada objeto al propietario y el bucket aplica MIME/tamaño.

Los grupos, membresías, preguntas, chats y estados usan tablas Supabase y RLS; la app no almacena esas entidades en `localStorage`. Los ajustes permiten cambiar visibilidad del perfil, envío con Intro, carga automática de multimedia, fondo del chat, tema claro/oscuro, tamaño de texto y movimiento reducido. Las preferencias de chat/apariencia se guardan bajo `pertineo.preferences` y, al iniciar sesión, también se sincronizan en el perfil de Supabase; sin sesión quedan solo en el navegador. El idioma no se persiste porque se vuelve a detectar del sistema. Nunca guarda sesiones, contactos ni mensajes. Las notificaciones push requieren la configuración de VAPID y la Edge Function descrita arriba. Las claves están en `quiz_answer_keys`, sin permisos de lectura para el cliente; el RPC autenticado `grade_group_quiz` evalúa y registra membresía si se aprueba, con hasta tres intentos por usuario/grupo. Mensajes y estados admiten contenido tipado, respuestas/reacciones, encuestas, tarjetas de perfil compartidas tras confirmación, ubicación puntual y ubicación en directo con parada y caducidad; los estados caducan a las 24 horas. Los adjuntos van al bucket privado `group-media`, con comprobación de tipo/firma y límite de 20 MB en el servidor, acceso por membresía y URL firmada de 90 segundos. No se admiten URLs externas como sustituto de archivos. No se incluye contenido de música.

La señalización de llamada del servidor/SQL solo acepta miembros y limita las llamadas mesh a 2–4 miembros. **Las llamadas de audio/vídeo están deshabilitadas en esta versión**: no hay TURN configurado ni un cliente WebRTC desplegado; la interfaz lo indica y no simula llamadas. Para preparar un TURN propio, configura `TURN_URLS` y `TURN_SHARED_SECRET` en `.env` con valores de tu instalación coturn compatible con credenciales REST. El secreto compartido debe permanecer solo en el servidor; nunca lo copies al HTML ni uses una clave service-role. Añadir estas variables por sí solo no habilita llamadas.

## Límites y verificación

- La instancia local usa Docker y tiene datos separados de cualquier proyecto Supabase remoto; el esquema no migra cuentas o grupos existentes. Haz copias de seguridad del volumen de Docker antes de reinstalarlo o restablecerlo.
- Las confirmaciones de correo están desactivadas solo para el desarrollo local. Google requiere credenciales y URL de retorno configuradas en el proyecto Supabase.
- No se proporcionó servidor TURN ni credenciales. Llamadas no disponibles; no hay verificación WebRTC, TURN o SFU en vivo.
- La traducción automática necesita configurar `GOOGLE_TRANSLATE_API_KEY`; las pruebas usan un proveedor simulado y no hacen llamadas externas.
- La recepción push requiere configurar VAPID y una Edge Function; sin eso, queda desactivada.
- Las pruebas usan Auth, PostgREST, Storage y OpenAI simulados. Verifican rechazo de sesiones/orígenes inválidos, autorización de propietario, almacenamiento de claves vía RPC y ausencia de respuestas correctas en JSON público, además de MIME/tamaño/membresía en subidas, caducidad de estados, validación de tipos de mensaje y denegación de señalización no autorizada. Las comprobaciones del esquema son estáticas; no prueban el comportamiento del motor PostgreSQL.
- Las APIs locales de generación/custom quiz están limitadas y protegidas, pero esta es una implementación de prototipo: no sustituye un despliegue revisado, observabilidad, mitigación distribuida de abuso ni una política de retención/recuperación.
- El banco de preguntas temático usa el proveedor compatible configurado en `OPENAI_BASE_URL` y `OPENAI_API_KEY`. Si apunta a un servicio externo, el tema y el texto de referencia se envían allí; no incluyas datos personales ni material confidencial.
- La app Android distribuida se compila con la URL HTTPS pública del backend y necesita Internet; no requiere conectarse por Wi-Fi al PC. Para desarrollo local sí puede usarse una URL LAN. Las notificaciones push y ciertas funciones del dispositivo requieren HTTPS y pueden no estar disponibles con HTTP local.
- En la actualización del 4 de diciembre de 2026 pasaron las 17 pruebas y se generaron los paquetes Web, el ejecutable portátil de Windows y el APK Android. Render responde HTTP 200 en la raíz, pero los recursos de autenticación y PWA faltan en la fuente de GitHub conectada; consulta «Estado del despliegue» antes de dar el acceso remoto por verificado. Las pruebas de Supabase usan servicios simulados y no validan el proyecto remoto.

## Pruebas

Ejecuta `npm test`. No hace llamadas externas. Para comprobaciones de sintaxis: `node --check server.js` y `node --check server.test.js`; el script inline de `index.html` se valida con `vm.Script`.
